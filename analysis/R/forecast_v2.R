#!/usr/bin/env Rscript
# Forecast v2: probability of meeting the 2030 renewable share target, from annual data.
#
# Follows the approach of Cherp et al. (2021) and Jakhmola et al. (2026, Nature Energy, "PROLONG"):
#   * Wind + solar share of generation (VRE) grows along an S-curve. A logistic curve
#     L / (1 + exp(-k (year - t0))) is fitted from "take-off" (first year with VRE >= 1% of
#     generation, the threshold of Cherp et al.). Uncertainty: residual bootstrap with refits.
#   * Hydro + bioenergy + other renewables ("other") is weather-driven: a linear trend over the last
#     10 years ("trend") or the mean of the last 5 years ("level"), plus year-to-year variability
#     resampled from the country's own history (droughts included).
#     Or "ratio": VRE displaces the other sources in proportion (needed where renewables are
#     already near 100%, e.g. Brazil, where wind and solar mostly displaced hydro's share).
#   * Total = VRE + other, capped to [0, 100]. P(meet) = share of simulated 2030 values >= target.
#   * Hindcast: fit with data up to 2015-2018, simulate the following years up to the last observed
#     year, and score against what happened. Benchmark: OLS line over the last 5 years of the total
#     share with a t-based prediction interval (the exploratory model).
#
# Usage: Rscript analysis/R/forecast_v2.R [gold_dir] [output_dir]

suppressPackageStartupMessages({
  library(DBI)
  library(duckdb)
  library(minpack.lm)
  library(ggplot2)
})

args <- commandArgs(trailingOnly = TRUE)
gold_dir <- if (length(args) >= 1) args[[1]] else file.path(Sys.getenv("ETT_DATA_DIR", "data"), "gold")
out_dir <- if (length(args) >= 2) args[[2]] else "analysis/output/forecast_v2"
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

PILOT <- c("BRA", "CAN", "IND", "DEU")   # countries shown in the figure
SCOPE <- if (length(args) >= 3) args[[3]] else "all"  # "all" countries with a target, or "pilot"
MIN_TRAIN_YEARS <- 10                 # hindcast needs at least this many years before the cutoff
LAST_COMPLETE_YEAR <- 2025      # same as dbt var last_complete_year; review every January
TARGET_YEAR <- 2030
TAKEOFF_PCT <- 1                # VRE share that marks take-off (Cherp et al., 2021)
MIN_POINTS <- 6                 # minimum years after take-off for a logistic fit
OTHER_TREND_YEARS <- 10
OTHER_LEVEL_YEARS <- 5
N_SIM <- 4000
N_SIM_HINDCAST <- 500
CUTOFFS <- 2015:2018
HYBRID_THRESHOLD <- 70          # ratio rule when the latest renewable share is >= 70% (set before
                                # the 65-country hindcast; see report)
CAL_LEVEL <- 0.8                # interval calibrated to cover 80% of hindcast outcomes
CAL_POOL_FROM <- 8              # horizons >= this are pooled (few hindcast cases)
CAL_FOLDS <- 5                  # countries split into folds to test the calibration honestly
set.seed(20301231)

file_in <- function(name) {
  f <- file.path(gold_dir, paste0(name, ".parquet"))
  stopifnot(file.exists(f))
  f
}
con <- dbConnect(duckdb(shared_home = FALSE))
on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE)
targets <- dbGetQuery(con, paste0("
  select country_code, renewable_share_target_pct as target_pct
  from read_parquet(", dbQuoteString(con, file_in("dim_targets_share_2030")), ")
  where review_status = 'ok'"))
COUNTRIES <- if (SCOPE == "pilot") PILOT else sort(targets$country_code)
country_list <- paste(dbQuoteString(con, COUNTRIES), collapse = ", ")

annual <- dbGetQuery(con, paste0("
  select country_code, country, year,
         renewable_share_pct as total,
         coalesce(wind_solar_share_pct, 0) as vre,
         renewable_share_pct - coalesce(wind_solar_share_pct, 0) as other
  from read_parquet(", dbQuoteString(con, file_in("fct_renewable_share_annual")), ")
  where country_code in (", country_list, ") and year <= ", LAST_COMPLETE_YEAR, "
  order by country_code, year"))
annual <- annual[stats::complete.cases(annual[, c("total", "vre", "other")]), ]
COUNTRIES <- intersect(COUNTRIES, unique(annual$country_code))
message(sprintf("Countries with a usable target and annual data: %d", length(COUNTRIES)))

# ---------------------------------------------------------------------------------------------
logistic <- function(year, L, k, t0) L / (1 + exp(-k * (year - t0)))

fit_logistic <- function(year, w, start = NULL) {
  lower <- c(L = max(w), k = 0.01, t0 = 1980)
  upper <- c(L = 100, k = 3, t0 = 2080)
  starts <- if (!is.null(start)) list(start) else {
    grid <- expand.grid(L = unique(pmin(100, max(w) * c(1.2, 2, 4))), k = c(0.15, 0.4, 0.8),
                        t0 = c(max(year), max(year) + 8))
    split(grid, seq_len(nrow(grid)))
  }
  best <- NULL
  for (s in starts) {
    s <- pmin(pmax(unlist(s), lower), upper)
    f <- tryCatch(nlsLM(w ~ logistic(year, L, k, t0), start = as.list(s), lower = lower,
                        upper = upper, control = nls.lm.control(maxiter = 200)),
                  error = function(e) NULL)
    if (!is.null(f) && (is.null(best) || deviance(f) < deviance(best))) best <- f
  }
  best
}

# Simulated VRE paths (rows = simulations, cols = future years).
simulate_vre <- function(year, w, future, n) {
  keep <- year >= (year[which(w >= TAKEOFF_PCT)[1]])
  if (is.na(keep[1]) || sum(keep, na.rm = TRUE) < MIN_POINTS) {
    return(list(paths = simulate_linear(year, w, future, n), method = "linear (no take-off yet)",
                params = c(L = NA, k = NA, t0 = NA)))
  }
  yr <- year[keep]; y <- w[keep]
  fit <- fit_logistic(yr, y)
  if (is.null(fit)) {
    return(list(paths = simulate_linear(year, w, future, n), method = "linear (logistic failed)",
                params = c(L = NA, k = NA, t0 = NA)))
  }
  est <- coef(fit); fitted_y <- fitted(fit); res <- residuals(fit)
  paths <- matrix(NA_real_, n, length(future))
  for (b in seq_len(n)) {
    yb <- fitted_y + sample(res, replace = TRUE)
    fb <- fit_logistic(yr, pmax(yb, 0), start = est)
    p <- if (is.null(fb)) est else coef(fb)
    paths[b, ] <- logistic(future, p[["L"]], p[["k"]], p[["t0"]]) + sample(res, length(future), replace = TRUE)
  }
  list(paths = pmax(paths, 0), method = "logistic", params = est)
}

# Steady growth ("cruising speed", Cherp et al. 2021; Jakhmola et al. 2026): future annual
# increments = mean recent increment (bootstrapped) + resampled year-to-year deviations, so the
# uncertainty widens with the horizon like a random walk with drift.
STEADY_YEARS <- 5
simulate_steady <- function(year, w, future, n) {
  inc <- tail(diff(w), STEADY_YEARS)
  dev <- inc - mean(inc)
  h <- length(future)
  paths <- t(sapply(seq_len(n), function(i) {
    g <- mean(sample(inc, replace = TRUE))
    tail(w, 1) + cumsum(g + sample(dev, h, replace = TRUE))
  }))
  if (h == 1) paths <- t(paths)
  pmax(paths, 0)
}

# OLS line on the last 5 years with a t-based prediction interval (benchmark and fallback).
simulate_linear <- function(year, y, future, n, years = 5) {
  d <- data.frame(year = tail(year, years), y = tail(y, years))
  fit <- lm(y ~ year, data = d)
  pr <- predict(fit, newdata = data.frame(year = future), se.fit = TRUE)
  se_pred <- sqrt(pr$se.fit^2 + pr$residual.scale^2)
  t(sapply(seq_len(n), function(i) pr$fit + se_pred * rt(1, df = fit$df.residual)))
}

# Hydro + bioenergy + other renewables: trend or level, plus resampled year-to-year variability.
simulate_other <- function(year, h, future, n, mode) {
  if (mode == "trend") {
    d <- data.frame(year = tail(year, OTHER_TREND_YEARS), y = tail(h, OTHER_TREND_YEARS))
    fit <- lm(y ~ year, data = d)
    res <- residuals(fit)
    t(sapply(seq_len(n), function(i) {
      fb <- lm(y ~ year, data = transform(d, y = fitted(fit) + sample(res, replace = TRUE)))
      predict(fb, newdata = data.frame(year = future)) + sample(res, length(future), replace = TRUE)
    }))
  } else {
    lvl <- tail(h, OTHER_LEVEL_YEARS)
    res <- tail(h, OTHER_TREND_YEARS) - mean(tail(h, OTHER_TREND_YEARS))
    t(sapply(seq_len(n), function(i) mean(sample(lvl, replace = TRUE)) + sample(res, length(future), replace = TRUE)))
  }
}

# "ratio": wind and solar displace the other sources in proportion. The share of the non-VRE
# remainder held by hydro/bio/other, r = other / (100 - VRE), is held at its recent level with
# historical variability, so total = VRE + r (100 - VRE) can never exceed 100%.
simulate_ratio <- function(df, vre_paths) {
  r <- df$other / pmax(100 - df$vre, 1e-6)
  lvl <- tail(r, OTHER_LEVEL_YEARS)
  dev <- tail(r, OTHER_TREND_YEARS) - mean(tail(r, OTHER_TREND_YEARS))
  h <- ncol(vre_paths)
  rr <- t(sapply(seq_len(nrow(vre_paths)), function(i) mean(sample(lvl, replace = TRUE)) + sample(dev, h, replace = TRUE)))
  if (h == 1) rr <- t(rr)
  pmin(pmax(rr, 0), 1) * (100 - pmin(vre_paths, 100))
}

simulate_total <- function(df, future, n, mode, vre_mode) {
  v <- if (vre_mode == "steady") {
    list(paths = simulate_steady(df$year, df$vre, future, n), method = "steady growth",
         params = c(L = NA, k = NA, t0 = NA))
  } else simulate_vre(df$year, df$vre, future, n)
  if (mode == "hybrid") mode <- if (tail(df$total, 1) >= HYBRID_THRESHOLD) "ratio" else "level"
  o <- if (mode == "ratio") simulate_ratio(df, v$paths) else simulate_other(df$year, df$other, future, n, mode)
  list(total = pmin(pmax(v$paths + o, 0), 100), vre = v)
}

# ---------------------------------------------------------------------------------------------
# Hindcast
score <- function(paths, actual) {
  q <- apply(paths, 2, quantile, probs = c(0.025, 0.1, 0.5, 0.9, 0.975))
  data.frame(actual = actual, q025 = q[1, ], q10 = q[2, ], q50 = q[3, ], q90 = q[4, ], q975 = q[5, ],
             abs_error = abs(q[3, ] - actual), covered_80 = actual >= q[2, ] & actual <= q[4, ])
}

# Logistic and trend variants lost clearly in the 65-country hindcast of 2026-12-16 (see report)
# and are no longer evaluated; the hybrid rule is pre-specified, not selected by this run.
V2_MODELS <- c("v2_steady_level", "v2_steady_ratio", "v2_steady_hybrid")
hindcast_rows <- list()
for (code in COUNTRIES) {
  df <- annual[annual$country_code == code, ]
  for (cut in CUTOFFS) {
    train <- df[df$year <= cut, ]; test <- df[df$year > cut, ]
    if (nrow(test) == 0 || nrow(train) < MIN_TRAIN_YEARS) next
    for (model in c(V2_MODELS, "linear_5y")) {
      paths <- if (model == "linear_5y") {
        pmin(pmax(simulate_linear(train$year, train$total, test$year, N_SIM_HINDCAST), 0), 100)
      } else {
        parts <- strsplit(model, "_")[[1]]
        simulate_total(train, test$year, N_SIM_HINDCAST, parts[3], parts[2])$total
      }
      hindcast_rows[[length(hindcast_rows) + 1]] <- cbind(
        data.frame(country_code = code, model = model, cutoff = cut, year = test$year,
                   horizon = test$year - cut, total_at_cutoff = tail(train$total, 1)),
        score(paths, test$total))
    }
  }
}
hindcast <- do.call(rbind, hindcast_rows)
write.csv(hindcast, file.path(out_dir, "hindcast_v2_detail.csv"), row.names = FALSE)

hc_summary <- aggregate(cbind(mae_pp = abs_error, coverage_80 = covered_80) ~ model, hindcast, mean)
hc_summary$n <- aggregate(abs_error ~ model, hindcast, length)$abs_error
hc_long <- aggregate(cbind(mae_pp = abs_error, coverage_80 = covered_80) ~ model,
                     hindcast[hindcast$horizon >= 5, ], mean)
names(hc_long)[2:3] <- c("mae_pp_h5plus", "coverage_80_h5plus")
hc_summary <- merge(hc_summary, hc_long, by = "model")
hindcast$group <- ifelse(hindcast$total_at_cutoff >= 70, "renewables >= 70% at cutoff",
                         "renewables < 70% at cutoff")
hc_by_group <- aggregate(cbind(mae_pp = abs_error, coverage_80 = covered_80) ~ model + group, hindcast, mean)
hc_by_group$n <- aggregate(abs_error ~ model + group, hindcast, length)$abs_error
write.csv(hc_by_group, file.path(out_dir, "hindcast_v2_by_group.csv"), row.names = FALSE)
hc_by_country <- aggregate(cbind(mae_pp = abs_error, coverage_80 = covered_80) ~ model + country_code, hindcast, mean)
write.csv(hc_summary, file.path(out_dir, "hindcast_v2_summary.csv"), row.names = FALSE)
write.csv(hc_by_country, file.path(out_dir, "hindcast_v2_by_country.csv"), row.names = FALSE)

vre_mode <- "steady"; mode <- "hybrid"

# ---------------------------------------------------------------------------------------------
# Interval calibration (normalised split-conformal / empirical prediction intervals; Lee & Scholtes
# 2014, Wang & Girolimetto 2026). For each hindcast case the score is the error of the median in
# units of the simulated 80% half-width on the side where the outcome fell. The calibration factor
# for horizon h is the conformal 80% quantile of the scores; simulated paths are then stretched
# around their median by that factor. Validity is checked out of sample by country folds.
EPS <- 0.05
cal_score <- function(d) ifelse(d$actual >= d$q50, (d$actual - d$q50) / pmax(d$q90 - d$q50, EPS),
                                (d$q50 - d$actual) / pmax(d$q50 - d$q10, EPS))
conformal_q <- function(x, level) {
  n <- length(x); k <- min(n, ceiling((n + 1) * level))
  sort(x)[k]
}
cal_factors <- function(d) {
  h <- pmin(d$horizon, CAL_POOL_FROM)
  f <- tapply(cal_score(d), h, conformal_q, level = CAL_LEVEL)
  setNames(cummax(as.numeric(f)), names(f))   # never narrower at longer horizons
}
factor_for <- function(f, h) unname(f[as.character(pmin(h, max(as.integer(names(f)))))])
covered_after <- function(d, f, lo, hi) {
  c <- factor_for(f, d$horizon)
  d$actual >= d$q50 - c * (d$q50 - d[[lo]]) & d$actual <= d$q50 + c * (d[[hi]] - d$q50)
}

hy <- hindcast[hindcast$model == "v2_steady_hybrid", ]
fold_of <- setNames(sample(rep_len(seq_len(CAL_FOLDS), length(COUNTRIES))), COUNTRIES)
hy$fold <- fold_of[hy$country_code]
hy$cal_cov80 <- NA; hy$cal_cov95 <- NA
for (k in seq_len(CAL_FOLDS)) {
  f <- cal_factors(hy[hy$fold != k, ])
  idx <- hy$fold == k
  hy$cal_cov80[idx] <- covered_after(hy[idx, ], f, "q10", "q90")
  hy$cal_cov95[idx] <- covered_after(hy[idx, ], f, "q025", "q975")
}
hy$raw_cov95 <- hy$actual >= hy$q025 & hy$actual <= hy$q975
CAL <- cal_factors(hy)
calibration <- data.frame(
  horizon = names(CAL), factor = round(CAL, 2),
  n = as.integer(table(pmin(hy$horizon, CAL_POOL_FROM))),
  raw_cov80 = round(tapply(hy$covered_80, pmin(hy$horizon, CAL_POOL_FROM), mean), 3),
  calibrated_cov80_out_of_fold = round(tapply(hy$cal_cov80, pmin(hy$horizon, CAL_POOL_FROM), mean), 3),
  raw_cov95 = round(tapply(hy$raw_cov95, pmin(hy$horizon, CAL_POOL_FROM), mean), 3),
  calibrated_cov95_out_of_fold = round(tapply(hy$cal_cov95, pmin(hy$horizon, CAL_POOL_FROM), mean), 3))
calibration <- rbind(calibration, data.frame(horizon = "all", factor = NA, n = nrow(hy),
  raw_cov80 = round(mean(hy$covered_80), 3), calibrated_cov80_out_of_fold = round(mean(hy$cal_cov80), 3),
  raw_cov95 = round(mean(hy$raw_cov95), 3), calibrated_cov95_out_of_fold = round(mean(hy$cal_cov95), 3)))
write.csv(calibration, file.path(out_dir, "calibration_v2.csv"), row.names = FALSE)

calibrate_paths <- function(paths, horizons) {
  m <- apply(paths, 2, median)
  c <- factor_for(CAL, horizons)
  out <- sweep(sweep(paths, 2, m), 2, c, `*`)
  pmin(pmax(sweep(out, 2, m, `+`), 0), 100)
}

# ---------------------------------------------------------------------------------------------
# Forecast to 2030
summary_rows <- list(); fan_rows <- list()
for (code in COUNTRIES) {
  df <- annual[annual$country_code == code, ]
  last <- max(df$year)
  future <- (last + 1):TARGET_YEAR
  sim <- simulate_total(df, future, N_SIM, mode, vre_mode)
  sim$total <- calibrate_paths(sim$total, future - last)
  other_rule <- if (tail(df$total, 1) >= HYBRID_THRESHOLD) "ratio" else "level"
  y2030 <- sim$total[, ncol(sim$total)]
  vre2030 <- sim$vre$paths[, ncol(sim$vre$paths)]
  tgt <- targets$target_pct[targets$country_code == code]
  tgt <- if (length(tgt) == 1) tgt else NA_real_
  q <- function(x, p) round(unname(quantile(x, p)), 1)
  p <- sim$vre$params
  summary_rows[[code]] <- data.frame(
    country_code = code, country = df$country[1], last_year = last,
    total_last_pct = round(tail(df$total, 1), 1), vre_last_pct = round(tail(df$vre, 1), 1),
    other_last_pct = round(tail(df$other, 1), 1),
    vre_method = sim$vre$method, vre_L = round(p[["L"]], 1), vre_k = round(p[["k"]], 3),
    vre_t0 = round(p[["t0"]], 1), other_mode = other_rule,
    calibration_factor_2030 = factor_for(CAL, TARGET_YEAR - last),
    vre_2030_median = q(vre2030, 0.5),
    total_2030_median = q(y2030, 0.5), total_2030_p10 = q(y2030, 0.1), total_2030_p90 = q(y2030, 0.9),
    total_2030_p2_5 = q(y2030, 0.025), total_2030_p97_5 = q(y2030, 0.975),
    target_2030_pct = round(tgt, 1),
    prob_meet_target = if (is.na(tgt)) NA_real_ else round(mean(y2030 >= tgt), 3)
  )
  band <- apply(sim$total, 2, quantile, probs = c(0.025, 0.1, 0.5, 0.9, 0.975))
  fan_rows[[code]] <- data.frame(country = df$country[1], year = c(last, future),
    lo95 = c(tail(df$total, 1), band[1, ]), lo80 = c(tail(df$total, 1), band[2, ]),
    median = c(tail(df$total, 1), band[3, ]), hi80 = c(tail(df$total, 1), band[4, ]),
    hi95 = c(tail(df$total, 1), band[5, ]))
}
summary_tbl <- do.call(rbind, summary_rows)
write.csv(summary_tbl, file.path(out_dir, "forecast_v2_summary.csv"), row.names = FALSE)

# ---------------------------------------------------------------------------------------------
theme_report <- theme_minimal(base_size = 11) +
  theme(panel.grid.minor = element_blank(), plot.title.position = "plot",
        plot.title = element_text(face = "bold"), strip.text = element_text(face = "bold", hjust = 0, size = 8.5))
fan <- do.call(rbind, fan_rows[intersect(PILOT, names(fan_rows))])
summary_tbl_all <- summary_tbl
summary_tbl <- summary_tbl[summary_tbl$country_code %in% PILOT, ]
annual_all <- annual
annual <- annual[annual$country_code %in% PILOT, ]
hist_long <- rbind(
  data.frame(country = annual$country, year = annual$year, series = "Total renewables", value = annual$total),
  data.frame(country = annual$country, year = annual$year, series = "Wind + solar", value = annual$vre),
  data.frame(country = annual$country, year = annual$year, series = "Hydro, bio and other", value = annual$other))
tgt_df <- merge(unique(annual[, c("country_code", "country")]), targets)
lab <- with(summary_tbl, setNames(ifelse(is.na(prob_meet_target),
  sprintf("%s: no usable target | 2030: %.0f%% (80%%: %.0f-%.0f)", country, total_2030_median, total_2030_p10, total_2030_p90),
  sprintf("%s: P(meet %.1f%%) = %.0f%% | 2030: %.0f%% (80%%: %.0f-%.0f)", country, target_2030_pct,
          100 * prob_meet_target, total_2030_median, total_2030_p10, total_2030_p90)), country))

p <- ggplot() +
  geom_ribbon(data = fan, aes(year, ymin = lo95, ymax = hi95), fill = "#1f6f8b", alpha = 0.15) +
  geom_ribbon(data = fan, aes(year, ymin = lo80, ymax = hi80), fill = "#1f6f8b", alpha = 0.3) +
  geom_line(data = fan, aes(year, median), colour = "#1f6f8b", linewidth = 0.7) +
  geom_line(data = hist_long, aes(year, value, colour = series), linewidth = 0.6) +
  geom_hline(data = tgt_df, aes(yintercept = target_pct), colour = "#c0392b", linetype = "dashed") +
  scale_colour_manual(values = c("Total renewables" = "grey20", "Wind + solar" = "#e07a1f",
                                 "Hydro, bio and other" = "#4a9c59")) +
  facet_wrap(~ country, ncol = 2, labeller = as_labeller(lab)) +
  coord_cartesian(ylim = c(0, 100)) +
  labs(title = "Renewable share of electricity generation: history and 2030 projection (model v2)",
       subtitle = sprintf("Annual data. Wind + solar: %s; hydro/bio/other: %s with historical variability. Bands: 80%% and 95%%. Dashed red: 2030 target.",
                         if (vre_mode == "steady") "steady growth at recent pace" else "logistic S-curve",
                         sprintf("level, or proportional displacement if renewables >= %d%%", HYBRID_THRESHOLD)),
       x = NULL, y = "% of generation", colour = NULL,
       caption = sprintf("Data: Ember (CC BY 4.0). %d simulations; intervals calibrated on 2015-2018 hindcast errors of %d countries.", N_SIM, length(COUNTRIES))) +
  theme_report + theme(legend.position = "top")
ggsave(file.path(out_dir, "forecast_v2_2030.png"), p, width = 11, height = 7.5, dpi = 150, bg = "white")

options(width = 220)
cat("\n## Hindcast (all countries, cutoffs", paste(range(CUTOFFS), collapse = "-"), ")\n")
print(hc_summary, row.names = FALSE, digits = 3)
cat("\n## Hindcast by group (renewable share at the cutoff year)\n")
print(hc_by_group, row.names = FALSE, digits = 3)
cat("\n## Hindcast, pilot countries\n")
print(hc_by_country[hc_by_country$country_code %in% PILOT, ], row.names = FALSE, digits = 3)
cat("\n## Interval calibration (hybrid model; coverage after calibration measured out of fold)\n")
print(calibration, row.names = FALSE)
cat("\n## Forecast v2 (steady VRE, hybrid other, calibrated intervals)\n")
print(summary_tbl_all[, c("country_code", "last_year", "total_last_pct", "vre_last_pct",
                          "total_2030_median", "total_2030_p10", "total_2030_p90",
                          "target_2030_pct", "prob_meet_target")], row.names = FALSE)
