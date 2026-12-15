"""Ember endpoints the pipeline ingests, with the minimum fields each record must carry.

Field names follow the Ember API v1 (https://api.ember-energy.org/v1/docs). If Ember renames a
field, ingestion fails loudly instead of loading NULLs downstream.
"""

from __future__ import annotations

from dataclasses import dataclass, field


@dataclass(frozen=True)
class Dataset:
    name: str
    endpoint: str
    required_fields: frozenset[str]
    params: dict[str, str] = field(default_factory=dict)


DATASETS: dict[str, Dataset] = {
    d.name: d
    for d in (
        Dataset(
            name="generation_monthly",
            endpoint="electricity-generation/monthly",
            required_fields=frozenset(
                {"entity", "entity_code", "date", "series", "generation_twh"}
            ),
            params={"is_aggregate_series": "false"},
        ),
        Dataset(
            name="generation_yearly",
            endpoint="electricity-generation/yearly",
            required_fields=frozenset(
                {"entity", "entity_code", "date", "series", "generation_twh"}
            ),
            params={"is_aggregate_series": "false"},
        ),
        Dataset(
            name="carbon_intensity_monthly",
            endpoint="carbon-intensity/monthly",
            required_fields=frozenset(
                {"entity", "entity_code", "date", "emissions_intensity_gco2_per_kwh"}
            ),
        ),
        Dataset(
            name="demand_yearly",
            endpoint="electricity-demand/yearly",
            required_fields=frozenset({"entity", "entity_code", "date"}),
        ),
    )
}
