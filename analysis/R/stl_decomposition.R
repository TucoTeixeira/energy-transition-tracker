#!/usr/bin/env Rscript
# STL decomposition of the monthly renewable share of generation.
#
# Separates each country's series into trend, seasonal and remainder components
# (Cleveland et al., 1990) and reports the strength of trend and seasonality
# (Wang, Smith & Hyndman, 2006). Reads the gold Parquet export; writes figures and a CSV.
#
# Usage: Rscript analysis/R/stl_decomposition.R [gold_dir] [output_dir]

suppressPackageStartupMessages({
  library(DBI)
  library(duckdb)
  library(ggplot2)
})

args <- commandArgs(trailingOnly = TRUE)
gold_dir <- if (length(args) >= 1) args[[1]] else file.path(Sys.getenv("ETT_DATA_DIR", "data"), "gold")
mix_file <- file.path(gold_dir, "fct_generation_mix_monthly.parquet")
stopifnot(file.exists(mix_file))
out_dir <- if (length(args) >= 2) args[[2]] else "analysis/output"
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

COUNTRIES <- c("BRA", "CAN", "IND", "DEU")
START <- as.Date("2015-01-01")  # or the first month Ember publishes (BRA 2018, IND 2019)
S_WINDOW <- 13                  # lets the seasonal pattern evolve slowly; robust to outliers

con <- dbConnect(duckdb(shared_home = FALSE))  # in-memory; reads the Parquet file
on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE)

# Monthly renewable share per country. Months whose published shares do not add up to
# 100 +/- 1 p.p. are dropped (DQ-05); the countries studied are large systems, so none should be.
country_list <- paste(dbQuoteString(con, COUNTRIES), collapse = ", ")
monthly <- dbGetQuery(con, paste0("
  select country_code, any_value(country) as country, month,
         100 * sum(share) filter (where is_renewable) as renewable_share_pct,
         100 * sum(share) as shares_total_pct
  from read_parquet(", dbQuoteString(con, mix_file), ")
  where country_code in (", country_list, ")
    and month >= ?
  group by country_code, month
  order by country_code, month"),
  params = list(START))
monthly$month <- as.Date(monthly$month)
monthly$renewable_share_pct[is.na(monthly$renewable_share_pct)] <- 0

bad <- abs(monthly$shares_total_pct - 100) > 1
if (any(bad)) {
  message(sprintf("Dropping %d month(s) whose shares do not sum to 100 +/- 1 p.p.", sum(bad)))
  monthly <- monthly[!bad, ]
}

strength <- function(component, remainder) {
  max(0, 1 - var(remainder) / var(component + remainder))
}

decompose_country <- function(df) {
  df <- df[order(df$month), ]
  expected <- seq(min(df$month), max(df$month), by = "month")
  if (length(expected) != nrow(df)) {
    stop(sprintf("%s: series has %d gap(s); STL needs a regular series",
                 df$country_code[1], length(expected) - nrow(df)))
  }
  start <- as.integer(format(df$month[1], c("%Y", "%m")))
  y <- ts(df$renewable_share_pct, start = start, frequency = 12)
  fit <- stl(y, s.window = S_WINDOW, robust = TRUE)
  comp <- as.data.frame(fit$time.series)

  last36 <- tail(seq_len(nrow(df)), 36)
  last60 <- tail(seq_len(nrow(df)), 60)
  years <- as.numeric(df$month[last60] - df$month[last60][1]) / 365.25

  list(
    components = data.frame(
      country = df$country[1], month = df$month,
      observed = df$renewable_share_pct,
      trend = comp$trend, seasonal = comp$seasonal, remainder = comp$remainder
    ),
    summary = data.frame(
      country_code = df$country_code[1],
      country = df$country[1],
      first_month = format(min(df$month), "%Y-%m"),
      last_month = format(max(df$month), "%Y-%m"),
      n_months = nrow(df),
      latest_trend_pct = round(tail(comp$trend, 1), 2),
      trend_slope_5y_pp_per_year = round(unname(coef(lm(comp$trend[last60] ~ years))[2]), 2),
      seasonal_amplitude_pp = round(diff(range(comp$seasonal[last36])), 2),
      peak_month = month.abb[as.integer(format(df$month[last36][which.max(comp$seasonal[last36])], "%m"))],
      trough_month = month.abb[as.integer(format(df$month[last36][which.min(comp$seasonal[last36])], "%m"))],
      remainder_sd_pp = round(sd(comp$remainder), 2),
      strength_trend = round(strength(comp$trend, comp$remainder), 3),
      strength_seasonal = round(strength(comp$seasonal, comp$remainder), 3)
    )
  )
}

results <- lapply(split(monthly, monthly$country_code), decompose_country)
summary_tbl <- do.call(rbind, lapply(results, `[[`, "summary"))
components <- do.call(rbind, lapply(results, `[[`, "components"))

write.csv(summary_tbl, file.path(out_dir, "stl_summary.csv"), row.names = FALSE)

# Long format for faceted plots
long <- rbind(
  data.frame(components[, c("country", "month")], panel = "1. Observed", value = components$observed),
  data.frame(components[, c("country", "month")], panel = "2. Trend", value = components$trend),
  data.frame(components[, c("country", "month")], panel = "3. Seasonal", value = components$seasonal),
  data.frame(components[, c("country", "month")], panel = "4. Remainder", value = components$remainder)
)

theme_report <- theme_minimal(base_size = 11) +
  theme(panel.grid.minor = element_blank(), plot.title.position = "plot",
        plot.title = element_text(face = "bold"), strip.text = element_text(face = "bold", hjust = 0))

for (cty in unique(components$country)) {
  d <- long[long$country == cty, ]
  s <- summary_tbl[summary_tbl$country == cty, ]
  p <- ggplot(d, aes(month, value)) +
    geom_hline(data = d[d$panel %in% c("3. Seasonal", "4. Remainder"), ], aes(yintercept = 0),
               colour = "grey70", linewidth = 0.3) +
    geom_line(colour = "#1f6f8b", linewidth = 0.5) +
    facet_grid(panel ~ ., scales = "free_y", switch = "y") +
    labs(
      title = sprintf("%s: renewable share of electricity generation, STL decomposition", cty),
      subtitle = sprintf(
        "Trend %.1f%% in %s, %+.2f p.p./year over 5 years | seasonal swing %.1f p.p. (peak %s, trough %s) | strength: trend %.2f, seasonal %.2f",
        s$latest_trend_pct, s$last_month, s$trend_slope_5y_pp_per_year, s$seasonal_amplitude_pp,
        s$peak_month, s$trough_month, s$strength_trend, s$strength_seasonal),
      x = NULL, y = "observed and trend: % of generation | seasonal and remainder: p.p.",
      caption = "Data: Ember (CC BY 4.0). STL with s.window = 13, robust fitting."
    ) +
    theme_report + theme(strip.placement = "outside", plot.subtitle = element_text(size = 8.5))
  ggsave(file.path(out_dir, sprintf("stl_%s.png", s$country_code)), p, width = 10, height = 7, dpi = 150, bg = "white")
}

trend_plot <- ggplot(components, aes(month, trend, colour = country)) +
  geom_line(linewidth = 0.8) +
  scale_colour_manual(values = c("#1f6f8b", "#e07a1f", "#4a9c59", "#9b4f96")) +
  labs(title = "Trend of the renewable share of generation (seasonality and noise removed)",
       x = NULL, y = "% of generation", colour = NULL,
       caption = "Data: Ember (CC BY 4.0). Trend component of STL (s.window = 13, robust).") +
  theme_report + theme(legend.position = "top")
ggsave(file.path(out_dir, "stl_trends.png"), trend_plot, width = 10, height = 5.5, dpi = 150, bg = "white")

print(summary_tbl, row.names = FALSE)
