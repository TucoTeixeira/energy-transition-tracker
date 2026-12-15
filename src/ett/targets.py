"""Bronze layer for Ember's 2030 renewable targets (public XLSX, CC BY 4.0).

Each sheet is stored as its own Parquet snapshot, partitioned by load date, like the API data.
The expected columns are checked so that a change in Ember's spreadsheet fails loudly.
"""

from __future__ import annotations

import datetime as dt
import io
import logging
from pathlib import Path

import httpx
import polars as pl

from ett.config import Settings

log = logging.getLogger(__name__)

TARGETS_URL = (
    "https://files.ember-energy.org/public-downloads/res_tracker/outputs/targets_download.xlsx"
)

# sheet name -> columns that must be present
SHEETS: dict[str, frozenset[str]] = {
    "share_target_wide": frozenset(
        {"country_code", "country_name", "target_year", "unit", "res_share_target"}
    ),
    "capacity_target_wide": frozenset(
        {"country_code", "country_name", "target_year", "unit", "res_capacity_target"}
    ),
    "raw_data_long": frozenset(
        {"COUNTRY_CODE", "TARGET_YEAR", "FUEL_CATEGORY", "METRIC", "VALUE", "SOURCE_ID"}
    ),
    "sources": frozenset({"SOURCE_ID", "COUNTRY_CODE", "SOURCE_NAME", "PUBLISHER", "LINK"}),
}


class TargetsError(RuntimeError):
    """Raised when the targets spreadsheet is missing a sheet or an expected column."""


def download(url: str = TARGETS_URL, timeout_s: float = 60.0) -> bytes:
    resp = httpx.get(url, timeout=timeout_s, follow_redirects=True)
    resp.raise_for_status()
    return resp.content


def parse(content: bytes) -> dict[str, pl.DataFrame]:
    frames = pl.read_excel(io.BytesIO(content), sheet_name=list(SHEETS))
    for name, required in SHEETS.items():
        missing = required - set(frames[name].columns)
        if missing:
            raise TargetsError(f"sheet {name!r} is missing columns {sorted(missing)}")
        if frames[name].is_empty():
            raise TargetsError(f"sheet {name!r} is empty")
    return frames


def bronze_path(settings: Settings, sheet: str, load_date: dt.date) -> Path:
    return (
        settings.bronze_dir
        / "ember_targets"
        / sheet
        / f"load_date={load_date.isoformat()}"
        / "data.parquet"
    )


def ingest_targets(
    settings: Settings,
    load_date: dt.date | None = None,
    content: bytes | None = None,
) -> dict[str, int]:
    load_date = load_date or dt.datetime.now(dt.UTC).date()
    frames = parse(content if content is not None else download(timeout_s=settings.timeout_s))
    rows: dict[str, int] = {}
    for name, frame in frames.items():
        path = bronze_path(settings, name, load_date)
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".parquet.tmp")
        frame.with_columns(pl.lit(load_date).alias("_load_date")).write_parquet(
            tmp, compression="zstd"
        )
        tmp.replace(path)
        rows[name] = frame.height
        log.info("bronze targets %s: %d rows", name, frame.height)
    return rows
