"""Diagnostic: which denominator does Ember use for share_of_generation_pct?

Tests candidate definitions against Ember's published share, row by row. Read-only.
  H1 (ours): source / total generation, net imports excluded
  H2:        source / (total generation + net imports), i.e. domestic supply
"""

from __future__ import annotations

import os
import sys

import duckdb

DATA_DIR = os.environ.get("ETT_DATA_DIR", "data")
SOURCE = f"{DATA_DIR}/bronze/ember/generation_monthly/load_date=*/data.parquet"

SETUP = """
create view rows as
select entity_code, cast(date as date) as month, series, generation_twh, share_of_generation_pct
from bronze where not is_aggregate_entity and not is_aggregate_series;

create view denoms as
select entity_code, month,
       sum(generation_twh) filter (where series <> 'Net imports')          as gen_total,
       sum(generation_twh)                                                 as supply_total,
       count(*) filter (where series = 'Net imports')                      as has_net_imports,
       count(*) filter (where series <> 'Net imports')                     as n_sources
from rows group by all;

create view cmp as
select r.*, d.has_net_imports > 0 as has_net_imports,
       d.gen_total,
       d.n_sources,
       100 * r.generation_twh / nullif(d.gen_total, 0)    as h1_pct,
       100 * r.generation_twh / nullif(d.supply_total, 0) as h2_pct
from rows r join denoms d using (entity_code, month)
where r.series <> 'Net imports' and r.share_of_generation_pct is not null;
"""

QUERIES = {
    "Rows matching each hypothesis (|diff| <= 0.1 p.p.)": """
        select count(*) as compared,
               count(*) filter (where abs(h1_pct - share_of_generation_pct) <= 0.1) as h1_match,
               count(*) filter (where abs(h2_pct - share_of_generation_pct) <= 0.1) as h2_match,
               count(*) filter (where abs(h1_pct - share_of_generation_pct) > 0.1
                                  and abs(h2_pct - share_of_generation_pct) > 0.1) as neither
        from cmp""",
    "Split by whether the country-month has a net imports row": """
        select has_net_imports, count(*) as compared,
               count(*) filter (where abs(h1_pct - share_of_generation_pct) <= 0.1) as h1_match,
               count(*) filter (where abs(h2_pct - share_of_generation_pct) <= 0.1) as h2_match
        from cmp group by all order by all""",
    "H1 mismatches by size of the country's monthly generation (rounding check)": """
        select case when gen_total < 1 then 'a) < 1 TWh'
                    when gen_total < 10 then 'b) 1-10 TWh'
                    when gen_total < 100 then 'c) 10-100 TWh'
                    else 'd) >= 100 TWh' end as monthly_generation,
               count(*) as compared,
               count(*) filter (where abs(h1_pct - share_of_generation_pct) > 0.1) as h1_mismatch,
               round(100.0 * h1_mismatch / compared, 1) as mismatch_pct
        from cmp group by all order by all""",
    "H1 mismatches beyond the worst-case error from 2-decimal rounding": """
        -- generation_twh is published rounded to 0.01 TWh (error <= 0.005 per value), so the
        -- share g/T can be off by up to 100 * (0.005 / T + g * 0.005 * n / T^2) p.p.
        select count(*) as compared,
               count(*) filter (where abs(h1_pct - share_of_generation_pct)
                     > 100 * (0.005 / gen_total + generation_twh * 0.005 * n_sources
                              / (gen_total * gen_total)) + 0.01) as beyond_rounding_bound
        from cmp where gen_total > 0""",
    "Sum of Ember's shares per country-month (generating sources only)": """
        with t as (
            select entity_code, month, sum(share_of_generation_pct) as total_pct,
                   count(*) as n, bool_or(has_net_imports) as has_net_imports
            from cmp group by all
        )
        select case when abs(total_pct - 100) <= 0.005 * n then 'a) within rounding'
                    when abs(total_pct - 100) <= 0.5 then 'b) off by <= 0.5 p.p.'
                    when abs(total_pct - 100) <= 5 then 'c) off by 0.5-5 p.p.'
                    else 'd) off by > 5 p.p.' end as bucket,
               count(*) as country_months,
               count(*) filter (where has_net_imports) as with_net_imports,
               round(min(total_pct), 2) as min_total_pct, round(max(total_pct), 2) as max_total_pct
        from t group by all order by all""",
    "Country-months whose Ember shares do not sum to 100 (top 10 by deviation)": """
        with t as (
            select entity_code, month, sum(share_of_generation_pct) as total_pct,
                   sum(generation_twh) as gen_twh, count(*) as n
            from cmp group by all
        )
        select t.entity_code, t.month, round(t.total_pct, 2) as total_pct, t.gen_twh, t.n,
               (select string_agg(
                    series || '=' || generation_twh || '/' || share_of_generation_pct, ', ')
                from cmp c where c.entity_code = t.entity_code and c.month = t.month) as detail
        from t where abs(total_pct - 100) > 0.005 * n
        order by abs(total_pct - 100) desc limit 10""",
    "Ember share-sum deviation by size of the country's monthly generation": """
        with t as (
            select entity_code, month, sum(share_of_generation_pct) as total_pct,
                   sum(generation_twh) as gen_twh, count(*) as n
            from cmp group by all
        )
        select case when gen_twh < 1 then 'a) < 1 TWh' when gen_twh < 10 then 'b) 1-10 TWh'
                    when gen_twh < 100 then 'c) 10-100 TWh' else 'd) >= 100 TWh' end as size,
               count(*) as country_months,
               count(*) filter (where abs(total_pct - 100) > 0.005 * n) as deviating,
               round(max(abs(total_pct - 100)), 3) as max_dev_pp
        from t group by all order by all""",
    "Deviating country-months in systems >= 10 TWh (top 5 by deviation)": """
        with t as (
            select entity_code, month, sum(share_of_generation_pct) as total_pct,
                   sum(generation_twh) as gen_twh, count(*) as n
            from cmp group by all
        )
        select t.entity_code, t.month, round(t.total_pct, 3) as total_pct, t.gen_twh, t.n,
               (select string_agg(series || '=' || generation_twh || '/'
                                  || share_of_generation_pct, ', ')
                from cmp c where c.entity_code = t.entity_code and c.month = t.month) as detail
        from t where gen_twh >= 10 and abs(total_pct - 100) > 0.005 * n
        order by abs(total_pct - 100) desc limit 5""",
    "Deviating country-months by year": """
        with t as (
            select entity_code, month, sum(share_of_generation_pct) as total_pct, count(*) as n
            from cmp group by all
        )
        select year(month) as year, count(*) as country_months,
               count(*) filter (where abs(total_pct - 100) > 0.005 * n) as deviating
        from t group by all order by year""",
    "Example: France, Dec 2025": """
        select series, generation_twh, share_of_generation_pct as ember_pct,
               round(h1_pct, 2) as h1_pct, round(h2_pct, 2) as h2_pct
        from cmp where entity_code = 'FRA' and month = '2025-12-01' order by generation_twh desc""",
    "Rows matching neither hypothesis (sample of 10)": """
        select entity_code, month, series, generation_twh, share_of_generation_pct as ember_pct,
               round(h1_pct, 2) as h1_pct, round(h2_pct, 2) as h2_pct
        from cmp
        where abs(h1_pct - share_of_generation_pct) > 0.1
          and abs(h2_pct - share_of_generation_pct) > 0.1
        order by abs(h1_pct - share_of_generation_pct) desc limit 10""",
}


def main() -> int:
    con = duckdb.connect()
    con.read_parquet(SOURCE, union_by_name=True).create_view("bronze")
    con.execute(SETUP)
    for title, sql in QUERIES.items():
        print(f"\n### {title}\n")
        print(con.sql(sql).df().to_markdown(index=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
