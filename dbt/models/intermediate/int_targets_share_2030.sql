-- 2030 renewable share target per country, rebuilt from the detailed records (DQ-06).
-- 1. Keep only the most recent vintage of share-of-generation records per country.
-- 2. Use the "Renewables" record when the vintage has one; otherwise sum the renewable components,
--    avoiding double counting of Wind with its onshore/offshore split.
-- 3. If every share in that vintage is <= 1, the vintage was recorded as fractions: multiply by 100.
with shares as (
    select * from {{ ref('stg_ember__targets_long') }}
    where metric = 'share_of_generation_pct'
      and target_year = 2030
      and value is not null
),

latest as (
    select * from shares
    qualify number_of_updates = max(number_of_updates) over (partition by country_code)
),

vintage as (
    select
        country_code,
        max(number_of_updates)  as number_of_updates,
        max(collection_year)    as collection_year,
        max(value) <= 1         as recorded_as_fraction,
        bool_or(fuel_category = 'Renewables')                         as has_renewables_record,
        bool_or(fuel_category in ('Onshore Wind', 'Offshore Wind'))   as has_wind_split,
        sum(value) filter (where fuel_category = 'Renewables')        as renewables_value,
        sum(value) filter (
            where fuel_category in ('Hydro', 'Solar', 'Bioenergy', 'Other Renewables',
                                    'Hydro, bio and other renewables', 'Rest of renewables',
                                    'Onshore Wind', 'Offshore Wind', 'Wind')
        )                                                             as components_value,
        sum(value) filter (where fuel_category = 'Wind')              as wind_value,
        min(source_id)          as source_id,
        count(distinct source_id) as n_sources
    from latest
    group by country_code
),

computed as (
    select
        *,
        case
            when has_renewables_record then renewables_value
            when has_wind_split then components_value - coalesce(wind_value, 0)
            else components_value
        end                                                     as raw_value,
        case when has_renewables_record then 'renewables_record'
             else 'sum_of_components' end                      as method
    from vintage
)

select
    country_code,
    raw_value * case when recorded_as_fraction then 100 else 1 end as renewable_share_target_pct,
    raw_value                                                       as published_value,
    recorded_as_fraction,
    method,
    number_of_updates,
    collection_year,
    source_id,
    n_sources
from computed
where raw_value is not null
