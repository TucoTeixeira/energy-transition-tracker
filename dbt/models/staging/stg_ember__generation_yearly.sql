-- Yearly generation by country and series, latest Ember snapshot. Ember's methodology states that
-- annual data is more accurate than summing months, so annual analyses use this model.
with source as (
    {{ latest_snapshot('generation_yearly') }}
)

select
    entity_code                             as country_code,
    entity                                  as country,
    cast(date as integer)                   as year,
    series                                  as source,
    cast(generation_twh as double)          as generation_twh,
    cast(share_of_generation_pct as double) as ember_share_pct,
    _load_date                              as loaded_at
from source
where not is_aggregate_entity
  and not is_aggregate_series
