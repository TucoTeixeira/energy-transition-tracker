"""Bronze layer: raw Ember records written to Parquet, partitioned by load date.

Re-running on the same day overwrites that day's partition (idempotent). Older partitions are
kept, so every published number can be traced back to the exact API snapshot it came from.
"""

from __future__ import annotations

import datetime as dt
import logging
from pathlib import Path

import polars as pl

from ett.config import Settings
from ett.datasets import DATASETS, Dataset
from ett.ember import EmberClient

log = logging.getLogger(__name__)


def bronze_path(settings: Settings, dataset: Dataset, load_date: dt.date) -> Path:
    return (
        settings.bronze_dir
        / "ember"
        / dataset.name
        / f"load_date={load_date.isoformat()}"
        / "data.parquet"
    )


def write_bronze(records: list[dict], path: Path, load_date: dt.date) -> int:
    if not records:
        raise ValueError(f"refusing to write an empty snapshot to {path}")
    frame = pl.DataFrame(records, infer_schema_length=None).with_columns(
        pl.lit(load_date).alias("_load_date")
    )
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".parquet.tmp")
    frame.write_parquet(tmp, compression="zstd")
    tmp.replace(path)  # atomic swap: readers never see a half-written file
    return frame.height


def ingest(
    settings: Settings,
    dataset_names: list[str] | None = None,
    start_date: str = "2000",
    load_date: dt.date | None = None,
    client: EmberClient | None = None,
) -> dict[str, int]:
    load_date = load_date or dt.datetime.now(dt.UTC).date()
    names = dataset_names or list(DATASETS)
    unknown = set(names) - DATASETS.keys()
    if unknown:
        raise ValueError(f"unknown datasets: {sorted(unknown)}")

    own_client = client is None
    client = client or EmberClient(settings)
    rows: dict[str, int] = {}
    try:
        for name in names:
            ds = DATASETS[name]
            records = client.fetch(ds, start_date=start_date)
            rows[name] = write_bronze(records, bronze_path(settings, ds, load_date), load_date)
            log.info("bronze %s: %d rows", name, rows[name])
    finally:
        if own_client:
            client.close()
    return rows
