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
       count(*) filter (where series = 'Net imports')                      as has_net_imports
from rows group by all;

create view cmp as
select r.*, d.has_net_imports > 0 as has_net_imports,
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
