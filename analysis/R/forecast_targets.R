#!/usr/bin/env Rscript
# Forecast of the monthly renewable share to 2030 and probability of meeting the 2030 target.
#
# Method (Hyndman & Athanasopoulos, Forecasting: Principles and Practice):
#   1. Logit transform of the share (keeps forecasts inside 0-100%).
#   2. Candidate models: ETS and ARIMA (automatic selection by AICc), benchmark: seasonal naive.
#   3. Rolling-origin cross-validation (horizon 1-24 months): RMSE and 80% interval coverage.
#      The model with the lower RMSE is used for the country.
#   4. Simulated future paths (bootstrapped residuals) to December 2030. Each path is turned into
#      an annual 2030 share with a generation-weighted mean of the months; the probability of
#      meeting the target is the share of paths at or above it.
#
# Usage: Rscript analysis/R/forecast_targets.R [gold_dir] [output_dir]

suppressPackageStartupMessages({
  library(DBI)
  library(duckdb)
  library(forecast)
  library(ggplot2)
})

args <- commandArgs(trailingOnly = TRUE)
gold_dir <- if (length(args) >= 1) args[[1]] else file.path(Sys.getenv("ETT_DATA_DIR", "data"), "gold")
out_dir <- if (length(args) >= 2) args[[2]] else "analysis/output/forecast"
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

COUNTRIES <- c("BRA", "CAN", "IND", "DEU")
START <- as.Date("2015-01-01")   # or the first month Ember publishes (BRA 2018, IND 2019)
END_YEAR <- 2030
N_PATHS <- 5000
CV_HORIZON <- 24                 # months ahead evaluated in cross-validation
CV_MIN_TRAIN <- 48               # first origin uses at least 4 years of data
CV_STEP <- 3                     # a new origin every 3 months
WEIGHT_YEARS <- 3                # years used for the monthly generation profile
set.seed(20301231)

file_in <- function(name) {
  f <- file.path(gold_dir, paste0(name, ".parquet"))
  stopifnot(file.exists(f))
  f
}

con <- dbConnect(duckdb(shared_home = FALSE))
on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE)
country_list <- paste(dbQuoteString(con, COUNTRIES), collapse = ", ")

monthly <- dbGetQuery(con, paste0("
  select country_code, any_value(country) as country, month,
         100 * coalesce(sum(share) filter (where is_renewable), 0) as renewable_share_pct,
         100 * sum(share) as shares_total_pct,
         sum(generation_twh) as total_generation_twh
  from read_parquet(", dbQuoteString(con, file_in("fct_generation_mix_monthly")), ")
  where country_code in (", country_list, ") and month >= ?
  group by country_code, month
  order by country_code, month"), params = list(START))
monthly$month <- as.Date(monthly$month)

bad <- abs(monthly$shares_total_pct - 100) > 1
if (any(bad)) {
  message(sprintf("Dropping %d month(s) whose shares do not sum to 100 +/- 1 p.p. (DQ-05)", sum(bad)))
  monthly <- monthly[!bad, ]
}

targets <- dbGetQuery(con, paste0("
  select country_code, renewable_share_target_pct as target_pct, review_status
  from read_parquet(", dbQuoteString(con, file_in("dim_targets_share_2030")), ")
  where country_code in (", country_list, ")"))

annual <- dbGetQuery(con, paste0("
  select country_code, year, renewable_share_pct as ember_annual_pct
  from read_parquet(", dbQuoteString(con, file_in("fct_renewable_share_annual")), ")
  where country_code in (", country_list, ")"))

# ---------------------------------------------------------------------------------------------
logit <- function(p) qlogis(pmin(pmax(p / 100, 1e-4), 1 - 1e-4))
inv_logit <- function(z) 100 * plogis(z)

fitters <- list(
  ETS = function(z) ets(z),
  ARIMA = function(z) auto.arima(z, stepwise = TRUE, approximation = FALSE),
  SNAIVE = function(z) snaive(z, h = 1)$model
)

forecast_model <- function(name, z, h, level = 80) {
  if (name == "SNAIVE") return(snaive(z, h = h, level = level))
  forecast(fitters[[name]](z), h = h, level = level)
}

# Rolling-origin cross-validation on the original (percentage) scale.
cross_validate <- function(z, y) {
  n <- length(z)
  origins <- seq(CV_MIN_TRAIN, n - 1, by = CV_STEP)
  rows <- list()
  for (o in origins) {
    train <- window(z, end = time(z)[o])
    h <- min(CV_HORIZON, n - o)
    actual <- y[(o + 1):(o + h)]
    for (m in names(fitters)) {
      fc <- tryCatch(forecast_model(m, train, h), error = function(e) NULL)
      if (is.null(fc)) next
      rows[[length(rows) + 1]] <- data.frame(
        model = m, origin = o, horizon = seq_len(h),
        error = actual - inv_logit(as.numeric(fc$mean)),
        covered = actual >= inv_logit(as.numeric(fc$lower)) & actual <= inv_logit(as.numeric(fc$upper))
      )
    }
  }
  cv <- do.call(rbind, rows)
  data.frame(
    model = names(fitters),
    rmse_pp = sapply(names(fitters), function(m) sqrt(mean(cv$error[cv$model == m]^2))),
    coverage_80 = sapply(names(fitters), function(m) mean(cv$covered[cv$model == m])),
    n_origins = length(origins)
  )
}

# Generation profile: share of the year's generation that falls in each calendar month.
month_weights <- function(df) {
  df$year <- as.integer(format(df$month, "%Y"))
  full_years <- as.integer(names(which(table(df$year) == 12)))
  recent <- df[df$year %in% tail(full_years, WEIGHT_YEARS), ]
  recent$w <- recent$total_generation_twh / ave(recent$total_generation_twh, recent$year, FUN = sum)
  w <- tapply(recent$w, as.integer(format(recent$month, "%m")), mean)
  as.numeric(w / sum(w))  # index = calendar month
}

run_country <- function(df) {
  df <- df[order(df$month), ]
  code <- df$country_code[1]
  expected <- seq(min(df$month), max(df$month), by = "month")
  if (length(expected) != nrow(df)) stop(code, ": series has gaps")

  start <- as.integer(format(df$month[1], c("%Y", "%m")))
  y <- df$renewable_share_pct
  z <- ts(logit(y), start = start, frequency = 12)

  cv <- cross_validate(z, y)
  candidates <- cv[cv$model != "SNAIVE", ]
  chosen <- candidates$model[which.min(candidates$rmse_pp)]
  fit <- fitters[[chosen]](z)

  last <- max(df$month)
  h <- (END_YEAR - as.integer(format(last, "%Y"))) * 12 + (12 - as.integer(format(last, "%m")))
  future_months <- seq(last, by = "month", length.out = h + 1)[-1]

  # Simulated paths with bootstrapped residuals (no normality assumption).
  paths <- replicate(N_PATHS, inv_logit(as.numeric(simulate(fit, nsim = h, bootstrap = TRUE))))
  w <- month_weights(df)
  in_2030 <- format(future_months, "%Y") == as.character(END_YEAR)
  annual_2030 <- colSums(paths[in_2030, ] * w[as.integer(format(future_months[in_2030], "%m"))])

  # Check of the annual aggregation: weighted mean of actual months vs Ember's annual value.
  df$year <- as.integer(format(df$month, "%Y"))
  yrs <- as.integer(names(which(table(df$year) == 12)))
  agg_check <- do.call(rbind, lapply(yrs, function(yr) {
    d <- df[df$year == yr, ]
    data.frame(year = yr, weighted_monthly_pct = sum(d$renewable_share_pct * w[as.integer(format(d$month, "%m"))]))
  }))
  agg_check <- merge(agg_check, annual[annual$country_code == code, ], by = "year")
  agg_diff <- agg_check$weighted_monthly_pct - agg_check$ember_annual_pct

  tgt <- targets[targets$country_code == code & targets$review_status == "ok", "target_pct"]
  tgt <- if (length(tgt) == 1) tgt else NA_real_

  pct <- function(x, p) unname(quantile(x, p))
  band <- t(apply(paths, 1, quantile, probs = c(0.025, 0.1, 0.5, 0.9, 0.975)))

  list(
    summary = data.frame(
      country_code = code, country = df$country[1],
      last_month = format(last, "%Y-%m"),
      model = chosen, model_spec = as.character(fit),
      cv_rmse_ets = round(cv$rmse_pp[cv$model == "ETS"], 2),
      cv_rmse_arima = round(cv$rmse_pp[cv$model == "ARIMA"], 2),
      cv_rmse_snaive = round(cv$rmse_pp[cv$model == "SNAIVE"], 2),
      cv_coverage_80_chosen = round(cv$coverage_80[cv$model == chosen], 2),
      cv_origins = cv$n_origins[1],
      share_2030_median = round(pct(annual_2030, 0.5), 1),
      share_2030_p10 = round(pct(annual_2030, 0.1), 1),
      share_2030_p90 = round(pct(annual_2030, 0.9), 1),
      share_2030_p2_5 = round(pct(annual_2030, 0.025), 1),
      share_2030_p97_5 = round(pct(annual_2030, 0.975), 1),
      target_2030_pct = round(tgt, 1),
      prob_meet_target = if (is.na(tgt)) NA_real_ else round(mean(annual_2030 >= tgt), 3),
      annual_agg_max_abs_diff_pp = round(max(abs(agg_diff)), 2),
      annual_agg_years_checked = length(agg_diff)
    ),
    history = data.frame(country = df$country[1], month = df$month, value = y),
    fan = data.frame(country = df$country[1], month = future_months,
                     lo95 = band[, 1], lo80 = band[, 2], median = band[, 3], hi80 = band[, 4], hi95 = band[, 5]),
    target = data.frame(country = df$country[1], target = tgt)
  )
}

results <- lapply(split(monthly, monthly$country_code), run_country)
pick <- function(k) do.call(rbind, lapply(results, `[[`, k))
summary_tbl <- pick("summary")
write.csv(summary_tbl, file.path(out_dir, "forecast_summary.csv"), row.names = FALSE)

# ---------------------------------------------------------------------------------------------
theme_report <- theme_minimal(base_size = 11) +
  theme(panel.grid.minor = element_blank(), plot.title.position = "plot",
        plot.title = element_text(face = "bold"), strip.text = element_text(face = "bold", hjust = 0))

hist_df <- pick("history")
hist_df <- hist_df[hist_df$month >= as.Date("2019-01-01"), ]
fan_df <- pick("fan")
tgt_df <- pick("target")
tgt_df <- tgt_df[!is.na(tgt_df$target), ]
lab <- with(summary_tbl, setNames(ifelse(
  is.na(prob_meet_target),
  sprintf("%s: no usable share target | 2030: %.0f%% (80%%: %.0f-%.0f)", country, share_2030_median, share_2030_p10, share_2030_p90),
  sprintf("%s: P(meet %.1f%% target) = %.0f%% | 2030: %.0f%% (80%%: %.0f-%.0f)", country, target_2030_pct,
          100 * prob_meet_target, share_2030_median, share_2030_p10, share_2030_p90)), country))

p <- ggplot() +
  geom_ribbon(data = fan_df, aes(month, ymin = lo95, ymax = hi95), fill = "#1f6f8b", alpha = 0.15) +
  geom_ribbon(data = fan_df, aes(month, ymin = lo80, ymax = hi80), fill = "#1f6f8b", alpha = 0.3) +
  geom_line(data = fan_df, aes(month, median), colour = "#1f6f8b", linewidth = 0.6) +
  geom_line(data = hist_df, aes(month, value), colour = "grey25", linewidth = 0.4) +
  geom_hline(data = tgt_df, aes(yintercept = target), colour = "#c0392b", linetype = "dashed") +
  facet_wrap(~ country, ncol = 2, scales = "free_y", labeller = as_labeller(lab)) +
  labs(title = "Renewable share of electricity generation: history and forecast to 2030",
       subtitle = "Monthly data (grey), median forecast (line), 80% and 95% prediction bands; dashed red = 2030 target",
       x = NULL, y = "% of generation",
       caption = sprintf("Data: Ember (CC BY 4.0). ETS/ARIMA on logit scale, %d simulated paths. Probabilities assume the model is right.", N_PATHS)) +
  theme_report + theme(strip.text = element_text(size = 8.5))
ggsave(file.path(out_dir, "forecast_2030.png"), p, width = 11, height = 7.5, dpi = 150, bg = "white")

options(width = 200)
print(summary_tbl, row.names = FALSE)
