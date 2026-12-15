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
    "Largest net exporters, 2025 (TWh)": """
        select country, round(sum(net_imports_twh), 1) as net_imports_twh
        from main_marts.fct_net_imports_monthly where year(month) = 2025
        group by country order by net_imports_twh limit 5""",
    "Our share vs Ember's published share (rows differing by more than 0.1 p.p.)": """
        select count(*) filter (where abs(share * 100 - ember_share_pct) > 0.1) as mismatches,
               count(*) as compared
        from main_marts.fct_generation_mix_monthly where ember_share_pct is not null""",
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
