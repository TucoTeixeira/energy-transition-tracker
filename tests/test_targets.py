from __future__ import annotations

import datetime as dt
import io
from pathlib import Path

import polars as pl
import pytest

from ett.config import Settings
from ett.targets import SHEETS, TargetsError, bronze_path, ingest_targets, parse


def workbook(drop: tuple[str, str] | None = None) -> bytes:
    buf = io.BytesIO()
    import xlsxwriter

    with xlsxwriter.Workbook(buf) as wb:
        for sheet, cols in SHEETS.items():
            cols = sorted(c for c in cols if (sheet, c) != drop)
            row = {c: ("BRA" if "code" in c.lower() else 1) for c in cols}
            pl.DataFrame([row]).write_excel(wb, worksheet=sheet)
    return buf.getvalue()


def test_parse_reads_all_sheets():
    frames = parse(workbook())
    assert set(frames) == set(SHEETS)


def test_missing_column_fails_loudly():
    with pytest.raises(TargetsError, match="res_share_target"):
        parse(workbook(drop=("share_target_wide", "res_share_target")))


def test_ingest_writes_one_snapshot_per_sheet(tmp_path: Path):
    s = Settings(ember_api_key="x", data_dir=tmp_path)
    day = dt.date(2026, 12, 15)
    rows = ingest_targets(s, load_date=day, content=workbook())
    assert rows == dict.fromkeys(SHEETS, 1)
    for sheet in SHEETS:
        frame = pl.read_parquet(bronze_path(s, sheet, day))
        assert frame["_load_date"].to_list() == [day]
