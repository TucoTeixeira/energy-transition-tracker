"""Diagnostic: where do negative generation values come from?

Reads the bronze snapshot of monthly generation and prints summary tables (Markdown) so they can
be reviewed in the GitHub Actions job summary. Read-only: changes no data.
"""

from __future__ import annotations

import os
import sys

import duckdb

DATA_DIR = os.environ.get("ETT_DATA_DIR", "data")
SOURCE = f"{DATA_DIR}/bronze/ember/generation_monthly/load_date=*/data.parquet"

QUERIES = {
    "Columns": "describe gen",
    "Rows and negative rows by series": """
        select series,
               count(*)                                   as rows,
               count(*) filter (where generation_twh < 0) as negative_rows,
               round(min(generation_twh), 3)              as min_twh,
               round(max(generation_twh), 3)              as max_twh
        from gen group by series order by negative_rows desc, series""",
    "Entities with most negative rows (top 15)": """
        select entity, entity_code, count(*) as negative_rows,
               round(min(generation_twh), 3) as min_twh
        from gen where generation_twh < 0
        group by all order by negative_rows desc limit 15""",
    "Most negative rows (sample of 10)": """
        select * exclude (_load_date) from gen
        where generation_twh < 0 order by generation_twh limit 10""",
    "Rows without a country code": """
        select count(distinct entity) as entities, count(*) as rows
        from gen where entity_code is null""",
}


def main() -> int:
    con = duckdb.connect()
    con.read_parquet(SOURCE, union_by_name=True).create_view("gen")
    for title, sql in QUERIES.items():
        frame = con.sql(sql).df()
        print(f"\n### {title}\n")
        print(frame.to_markdown(index=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
