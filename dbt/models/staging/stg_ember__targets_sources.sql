with source as (
    {{ latest_snapshot('sources', source='ember_targets') }}
)

select
    cast("SOURCE_ID" as integer) as source_id,
    "COUNTRY_CODE"               as country_code,
    "SOURCE_NAME"                as source_name,
    "PUBLISHER"                  as publisher,
    "SOURCE_TYPE"                as source_type,
    "ANNOUNCEMENT_DATE"          as announcement_date,
    "LINK"                       as link
from source
