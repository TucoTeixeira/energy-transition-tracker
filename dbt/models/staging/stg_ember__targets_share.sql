-- National 2030 targets for the renewable share of electricity generation (%), latest snapshot.
-- Values are kept as published; range problems are flagged, not silently fixed (see DQ-06).
with source as (
    {{ latest_snapshot('share_target_wide', source='ember_targets') }}
)

select
    country_code,
    country_name                              as country,
    cast(target_year as integer)              as target_year,
    cast(res_share_target as double)          as renewable_share_target_pct,
    cast(res_capacity_target as double)       as renewable_capacity_target_gw,
    cast(res_share_target as double) not between 0 and 100
                                              as is_share_out_of_range,
    _load_date                                as loaded_at
from source
where country_code is not null
