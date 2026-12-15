"""Runtime settings, read from environment variables only (no secrets in code or files)."""

from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path


class ConfigError(RuntimeError):
    """Raised when a required setting is missing."""


@dataclass(frozen=True)
class Settings:
    ember_api_key: str = field(repr=False)  # repr=False keeps the key out of logs and tracebacks
    data_dir: Path
    ember_base_url: str = "https://api.ember-energy.org/v1"
    timeout_s: float = 60.0
    max_retries: int = 4

    @property
    def bronze_dir(self) -> Path:
        return self.data_dir / "bronze"

    @property
    def warehouse_path(self) -> Path:
        return self.data_dir / "warehouse.duckdb"


def load_settings() -> Settings:
    key = os.environ.get("EMBER_API_KEY", "").strip()
    if not key:
        raise ConfigError(
            "EMBER_API_KEY is not set. Get a free key at https://ember-energy.org/data/api "
            "and export it (locally via .env, in CI via GitHub Secrets)."
        )
    return Settings(
        ember_api_key=key,
        data_dir=Path(os.environ.get("ETT_DATA_DIR", "data")),
    )
