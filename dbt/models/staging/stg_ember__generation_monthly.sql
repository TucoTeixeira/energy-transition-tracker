with source as (
    {{ latest_snapshot('generation_monthly') }}
)

select
    entity_code                             as country_code,
    entity                                  as country,
    cast(date as date)                      as month,
    series                                  as source,
    cast(generation_twh as double)          as generation_twh,
    cast(share_of_generation_pct as double) as ember_share_pct,
    _load_date                              as loaded_at
from source
-- Countries only: regional aggregates (World, EU, G20...) are flagged by Ember itself.
where not is_aggregate_entity
  and not is_aggregate_series
