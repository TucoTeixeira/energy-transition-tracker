from __future__ import annotations

import datetime as dt
from pathlib import Path

import httpx
import polars as pl
import pytest

from ett.config import Settings
from ett.datasets import DATASETS
from ett.ember import EmberClient, EmberError
from ett.ingest import bronze_path, ingest

SECRET = "test-key-should-never-leak"
GEN = DATASETS["generation_monthly"]
ROW = {
    "entity": "Brazil",
    "entity_code": "BRA",
    "date": "2025-01-01",
    "series": "Solar",
    "generation_twh": 5.1,
}


def settings(tmp_path: Path) -> Settings:
    return Settings(ember_api_key=SECRET, data_dir=tmp_path, max_retries=2)


def client_with(handler, tmp_path: Path) -> EmberClient:
    return EmberClient(
        settings(tmp_path), transport=httpx.MockTransport(handler), sleep=lambda s: None
    )


def test_fetch_sends_key_and_params(tmp_path):
    seen = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen.update(request.url.params)
        seen["path"] = request.url.path
        return httpx.Response(200, json={"stats": {}, "data": [ROW]})

    with client_with(handler, tmp_path) as c:
        assert c.fetch(GEN, start_date="2020") == [ROW]
    assert seen["path"].endswith("/electricity-generation/monthly")
    assert seen["api_key"] == SECRET
    assert seen["start_date"] == "2020"


def test_retries_then_succeeds(tmp_path):
    calls = iter([503, 429, 200])

    def handler(request):
        code = next(calls)
        return httpx.Response(code, json={"data": [ROW]} if code == 200 else {})

    with client_with(handler, tmp_path) as c:
        assert len(c.fetch(GEN, "2020")) == 1


def test_client_error_fails_fast_without_leaking_key(tmp_path):
    def handler(request):
        return httpx.Response(401)

    with client_with(handler, tmp_path) as c, pytest.raises(EmberError) as err:
        c.fetch(GEN, "2020")
    assert SECRET not in str(err.value)
    assert SECRET not in repr(settings(tmp_path))


def test_schema_drift_is_rejected(tmp_path):
    bad = {k: v for k, v in ROW.items() if k != "generation_twh"}

    def handler(request):
        return httpx.Response(200, json={"data": [bad]})

    with client_with(handler, tmp_path) as c, pytest.raises(EmberError, match="generation_twh"):
        c.fetch(GEN, "2020")


def test_ingest_writes_idempotent_bronze(tmp_path):
    def handler(request):
        return httpx.Response(200, json={"data": [ROW, {**ROW, "series": "Wind"}]})

    s = settings(tmp_path)
    day = dt.date(2026, 12, 15)
    for _ in range(2):  # second run overwrites, does not duplicate
        with client_with(handler, tmp_path) as c:
            rows = ingest(s, ["generation_monthly"], load_date=day, client=c)
    assert rows == {"generation_monthly": 2}
    frame = pl.read_parquet(bronze_path(s, GEN, day))
    assert frame.height == 2
    assert frame["_load_date"].unique().to_list() == [day]


def test_empty_snapshot_is_refused(tmp_path):
    def handler(request):
        return httpx.Response(200, json={"data": []})

    with client_with(handler, tmp_path) as c, pytest.raises(ValueError, match="empty"):
        ingest(settings(tmp_path), ["generation_monthly"], client=c)
