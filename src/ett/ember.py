"""Minimal, defensive client for the Ember API v1.

- Retries with exponential backoff on 429 and 5xx; fails fast on other 4xx.
- Validates the response contract ({"data": [...]} plus required fields per record).
- Never logs the API key: request URLs are logged without query parameters.
"""

from __future__ import annotations

import logging
import time
from collections.abc import Callable
from typing import Any

import httpx

from ett.config import Settings
from ett.datasets import Dataset

log = logging.getLogger(__name__)

RETRYABLE_STATUS = frozenset({429, 500, 502, 503, 504})


class EmberError(RuntimeError):
    """Raised when the Ember API returns an unusable response."""


class EmberClient:
    def __init__(
        self,
        settings: Settings,
        *,
        transport: httpx.BaseTransport | None = None,
        sleep: Callable[[float], None] = time.sleep,
    ) -> None:
        self._settings = settings
        self._sleep = sleep
        self._http = httpx.Client(
            base_url=settings.ember_base_url,
            timeout=settings.timeout_s,
            transport=transport,
            headers={"User-Agent": "energy-transition-tracker/0.1"},
        )

    def __enter__(self) -> EmberClient:
        return self

    def __exit__(self, *exc: object) -> None:
        self.close()

    def close(self) -> None:
        self._http.close()

    def _get(self, endpoint: str, params: dict[str, str]) -> dict[str, Any]:
        query = {**params, "api_key": self._settings.ember_api_key}
        attempts = self._settings.max_retries + 1
        for attempt in range(1, attempts + 1):
            try:
                resp = self._http.get(f"/{endpoint}", params=query)
            except httpx.TransportError as exc:
                if attempt == attempts:
                    raise EmberError(f"{endpoint}: network error after {attempt} tries") from exc
                self._backoff(endpoint, attempt, type(exc).__name__)
                continue

            if resp.status_code in RETRYABLE_STATUS and attempt < attempts:
                self._backoff(endpoint, attempt, f"HTTP {resp.status_code}")
                continue
            if resp.status_code != 200:
                # Do not echo resp.url: it contains the key.
                raise EmberError(f"{endpoint}: HTTP {resp.status_code}")
            try:
                return resp.json()
            except ValueError as exc:
                raise EmberError(f"{endpoint}: response is not JSON") from exc
        raise EmberError(f"{endpoint}: exhausted retries")  # pragma: no cover

    def _backoff(self, endpoint: str, attempt: int, reason: str) -> None:
        delay = min(2.0**attempt, 60.0)
        log.warning("ember %s: %s, retry %d in %.0fs", endpoint, reason, attempt, delay)
        self._sleep(delay)

    def fetch(self, dataset: Dataset, start_date: str, end_date: str | None = None) -> list[dict]:
        params = {**dataset.params, "start_date": start_date}
        if end_date:
            params["end_date"] = end_date
        payload = self._get(dataset.endpoint, params)

        records = payload.get("data") if isinstance(payload, dict) else None
        if not isinstance(records, list):
            raise EmberError(f"{dataset.endpoint}: response has no 'data' list")
        for i, rec in enumerate(records):
            missing = dataset.required_fields - rec.keys()
            if missing:
                raise EmberError(
                    f"{dataset.endpoint}: schema drift, record {i} missing {sorted(missing)}"
                )
        log.info("ember %s start=%s rows=%d", dataset.endpoint, start_date, len(records))
        return records
