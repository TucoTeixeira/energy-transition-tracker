"""Diagnostic: is Ember's share computed against its own "total generation" aggregate series?

Downloads the aggregate series of monthly generation (not stored anywhere), compares Ember's total
with the sum of the individual sources from the latest bronze snapshot, and tests whether shares
match source / Ember total. Read-only. Needs EMBER_API_KEY.
"""

from __future__ import annotations

import os
import sys

import duckdb
import polars as pl

from ett.config import load_settings
from ett.datasets import Dataset
from ett.ember import EmberClient

DATA_DIR = os.environ.get("ETT_DATA_DIR", "data")
SOURCE = f"{DATA_DIR}/bronze/ember/generation_monthly/load_date=*/data.parquet"

AGGREGATES = Dataset(
    name="generation_monthly_aggregate_series",
    endpoint="electricity-generation/monthly",
    required_fields=frozenset({"entity_code", "date", "series", "generation_twh"}),
    params={"is_aggregate_series": "true"},
)

SETUP = """
create view parts as
select entity_code, cast(date as date) as month, series, generation_twh, share_of_generation_pct
from bronze where not is_aggregate_entity and not is_aggregate_series and series <> 'Net imports';

create view agg as
select entity_code, cast(date as date) as month, series, generation_twh
from aggregates where not coalesce(is_aggregate_entity, false);
"""

QUERIES = {
    "Aggregate series returned by the API": """
        select series, count(*) as rows, round(min(generation_twh), 2) as min_twh,
               round(max(generation_twh), 2) as max_twh
        from agg group by series order by series""",
}

TOTAL_QUERIES = {
    "Ember total vs sum of sources (country-months)": """
        with s as (select entity_code, month, sum(generation_twh) as sum_parts, count(*) as n
                   from parts group by all)
        select case when abs(t.generation_twh - s.sum_parts) <= 0.005 * (s.n + 1)
                        then 'a) equal within rounding'
                    when t.generation_twh > s.sum_parts then 'b) Ember total larger'
                    else 'c) Ember total smaller' end as comparison,
               count(*) as country_months,
               round(median(t.generation_twh - s.sum_parts), 3) as median_gap_twh,
               round(max(abs(t.generation_twh - s.sum_parts)), 3) as max_abs_gap_twh
        from s join agg t using (entity_code, month)
        where t.series = '{total}'
        group by all order by all""",
    "Shares tested against Ember's total (rows within 0.1 p.p.)": """
        select count(*) as compared,
               count(*) filter (where abs(100 * p.generation_twh / t.generation_twh
                                          - p.share_of_generation_pct) <= 0.1) as match_total
        from parts p join agg t using (entity_code, month)
        where t.series = '{total}' and t.generation_twh > 0""",
    "Largest gaps between Ember total and sum of sources (top 10)": """
        with s as (select entity_code, month, sum(generation_twh) as sum_parts
                   from parts group by all)
        select entity_code, month, t.generation_twh as ember_total,
               round(s.sum_parts, 2) as sum_parts,
               round(t.generation_twh - s.sum_parts, 2) as gap_twh
        from s join agg t using (entity_code, month)
        where t.series = '{total}'
        order by abs(t.generation_twh - s.sum_parts) desc limit 10""",
}


def main() -> int:
    settings = load_settings()
    with EmberClient(settings) as client:
        records = client.fetch(AGGREGATES, start_date="2000")
    con = duckdb.connect()
    con.register("aggregates", pl.DataFrame(records, infer_schema_length=None).to_arrow())
    con.read_parquet(SOURCE, union_by_name=True).create_view("bronze")
    con.execute(SETUP)

    for title, sql in QUERIES.items():
        print(f"\n### {title}\n")
        print(con.sql(sql).df().to_markdown(index=False))

    names = [r[0] for r in con.sql("select distinct series from agg").fetchall()]
    total = next((n for n in names if "total" in n.lower()), None)
    if total is None:
        print("\nNo aggregate series with 'total' in its name; stopping here.")
        return 0
    print(f"\nUsing aggregate series: **{total}**")
    for title, sql in TOTAL_QUERIES.items():
        print(f"\n### {title}\n")
        print(
            con.sql(sql.replace("{total}", total.replace("'", "''"))).df().to_markdown(index=False)
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
