with source as (
    {{ latest_snapshot('generation_monthly') }}
)

select
    entity_code                         as country_code,
    entity                              as country,
    cast(date as date)                  as month,
    series                              as source,
    cast(generation_twh as double)      as generation_twh,
    _load_date                          as loaded_at
from source
where entity_code is not null           -- drops regional aggregates (World, EU, ...)
