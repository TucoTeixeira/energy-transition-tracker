"""Post-run summary of the gold tables, written as Markdown to the GitHub Actions job summary.

Gives a quick, human-readable check after every scheduled run. Read-only.
"""

from __future__ import annotations

import os
import sys

import duckdb

DB = os.path.join(os.environ.get("ETT_DATA_DIR", "data"), "warehouse.duckdb")

QUERIES = {
    "Coverage": """
        select count(*) as rows, count(distinct country_code) as countries,
               strftime(min(month), '%Y-%m') as first_month,
               strftime(max(month), '%Y-%m') as last_month
        from main_marts.fct_generation_mix_monthly""",
    "Countries reporting per month (last 6 months)": """
        select strftime(month, '%Y-%m') as month, count(distinct country_code) as countries
        from main_marts.fct_generation_mix_monthly group by all order by month desc limit 6""",
    "Share of clean and solar+wind power, Brazil and largest systems, 2025": """
        with y as (
            select country, sum(generation_twh) as twh,
                   sum(generation_twh) filter (where is_clean) as clean_twh,
                   sum(generation_twh) filter (where is_variable_renewable) as vre_twh
            from main_marts.fct_generation_mix_monthly where year(month) = 2025 group by country
        )
        select country, round(twh) as generation_twh,
               round(100 * clean_twh / twh, 1) as clean_pct,
               round(100 * vre_twh / twh, 1) as solar_wind_pct
        from y
        where country = 'Brazil' or twh >= (select quantile_disc(twh, 0.95) from y)
        order by twh desc""",
    "2030 share-target coverage of the countries in the generation data": """
        with mix as (select distinct country_code from main_marts.fct_generation_mix_monthly),
             tgt as (select country_code from main_marts.dim_targets_share_2030
                     where review_status = 'ok')
        select count(*) filter (where t.country_code is not null) as with_share_target,
               count(*) filter (where t.country_code is null) as without_share_target,
               count(*) as countries_in_generation_data
        from mix left join tgt t using (country_code)""",
    "2030 share targets that differ from Ember's summary sheet": """
        select country_code, country, renewable_share_target_pct as rebuilt_pct,
               summary_sheet_value, method, recorded_as_fraction, review_status, collection_year
        from main_marts.dim_targets_share_2030
        where summary_sheet_value is null
           or abs(renewable_share_target_pct - summary_sheet_value) > 0.01
        order by country_code""",
    "Largest net exporters, 2025 (TWh)": """
        select country, round(sum(net_imports_twh), 1) as net_imports_twh
        from main_marts.fct_net_imports_monthly where year(month) = 2025
        group by country order by net_imports_twh limit 5""",
    "Computed share vs Ember's official share (rows beyond the rounding error bound)": """
        select count(*) filter (where abs(share_computed - share) * 100
                    > 100 * (0.005 / total_generation_twh
                             + generation_twh * 0.005 * n_sources
                               / (total_generation_twh * total_generation_twh)) + 0.01)
                    as beyond_bound,
               count(*) as compared
        from main_marts.fct_generation_mix_monthly
        where not share_is_computed and total_generation_twh > 0""",
}


def main() -> int:
    con = duckdb.connect(DB, read_only=True)
    print("## Pipeline summary")
    for title, sql in QUERIES.items():
        print(f"\n### {title}\n")
        print(con.sql(sql).df().to_markdown(index=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
