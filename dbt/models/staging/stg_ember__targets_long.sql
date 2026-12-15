-- Detailed target records (one row per country, target year, fuel, metric and source vintage).
with source as (
    {{ latest_snapshot('raw_data_long', source='ember_targets') }}
)

select
    "COUNTRY_CODE"                     as country_code,
    cast("TARGET_YEAR" as integer)     as target_year,
    "FUEL_CATEGORY"                    as fuel_category,
    "METRIC"                           as metric,
    cast("VALUE" as double)            as value,
    cast("SOURCE_ID" as integer)       as source_id,
    cast("NUMBER_OF_UPDATES" as integer) as number_of_updates,
    cast("COLLECTION_YEAR" as integer) as collection_year,
    _load_date                         as loaded_at
from source
