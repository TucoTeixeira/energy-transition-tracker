"""Export every gold (marts) table to Parquet in data/gold/.

Parquet is the hand-off format for the R analysis, the dashboard and Power BI: it is readable by
any tool and independent of the DuckDB file-format version.
"""

from __future__ import annotations

import os
import sys
from pathlib import Path

import duckdb

DATA_DIR = Path(os.environ.get("ETT_DATA_DIR", "data"))


def main() -> int:
    out = DATA_DIR / "gold"
    out.mkdir(parents=True, exist_ok=True)
    con = duckdb.connect(str(DATA_DIR / "warehouse.duckdb"), read_only=True)
    tables = [
        r[0]
        for r in con.sql(
            "select table_name from information_schema.tables "
            "where table_schema = 'main_marts' order by table_name"
        ).fetchall()
    ]
    for name in tables:
        target = out / f"{name}.parquet"
        con.table(f"main_marts.{name}").write_parquet(str(target), compression="zstd")
        print(f"{name}: {target}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
