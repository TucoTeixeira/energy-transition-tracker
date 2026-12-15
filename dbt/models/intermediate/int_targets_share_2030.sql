-- 2030 renewable share target per country, rebuilt from the detailed records (DQ-06).
-- 1. The latest vintage (highest number_of_updates) of share-of-generation records wins, even if
--    its renewable value is empty: then the country has no current share target (e.g. GBR).
-- 2. Use the "Renewables" record when present; otherwise sum the renewable components (the Wind
--    total is dropped when the onshore/offshore split is present, to avoid double counting).
-- 3. Units: if every value in the vintage is <= 1 the vintage was recorded as fractions (x100).
--    If only the "Renewables" record is <= 1 while the components are percentages, that record
--    alone is a fraction (e.g. HUN 0.42 next to Solar 30.7).
with shares as (
    select * from {{ ref('stg_ember__targets_long') }}
    where metric = 'share_of_generation_pct' and target_year = 2030
),

latest as (
    select * from shares
    qualify number_of_updates = max(number_of_updates) over (partition by country_code)
),

renewable_fuels as (
    select unnest([
        'Hydro', 'Solar', 'Bioenergy', 'Other Renewables', 'Hydro, bio and other renewables',
        'Rest of renewables', 'Onshore Wind', 'Offshore Wind', 'Wind'
    ]) as fuel_category
),

vintage as (
    select
        l.country_code,
        max(l.number_of_updates)                                          as number_of_updates,
        max(l.collection_year)                                            as collection_year,
        max(l.value) <= 1                                                 as all_fractions,
        bool_or(l.fuel_category in ('Onshore Wind', 'Offshore Wind') and l.value is not null)
                                                                          as has_wind_split,
        max(l.value) filter (where l.fuel_category = 'Renewables')        as renewables_value,
        sum(l.value) filter (where r.fuel_category is not null)           as components_value,
        sum(l.value) filter (where l.fuel_category = 'Wind')              as wind_value,
        -- components are incomplete when a renewable component row exists with an empty value
        not bool_or(r.fuel_category is not null and l.value is null)      as components_complete,
        min(l.source_id)                                                  as source_id
    from latest l
    left join renewable_fuels r using (fuel_category)
    group by l.country_code
),

computed as (
    select
        *,
        case
            when renewables_value is not null then 'renewables_record'
            when components_value is not null then 'sum_of_components'
        end                                                               as method,
        case
            when renewables_value is not null then renewables_value
            when has_wind_split then components_value - coalesce(wind_value, 0)
            else components_value
        end                                                               as published_value,
        case
            when all_fractions then 'whole_vintage_in_fractions'
            when renewables_value is not null and renewables_value <= 1
                 and components_value > 1 then 'renewables_record_in_fraction'
        end                                                               as fraction_fix
    from vintage
)

select
    country_code,
    published_value * case when fraction_fix is not null then 100 else 1 end
                                                       as renewable_share_target_pct,
    published_value,
    fraction_fix,
    method,
    -- Internal consistency: renewable record vs sum of components (same units), when both exist.
    -- Only meaningful when the components are complete (SVN 2026 has empty solar and wind rows).
    case when renewables_value is not null and components_value is not null and components_complete
         then abs(renewables_value * case when fraction_fix is not null then 100 else 1 end
                  - (components_value - case when has_wind_split then coalesce(wind_value, 0)
                                             else 0 end)
                    * case when fraction_fix = 'whole_vintage_in_fractions' then 100 else 1 end)
    end                                                as renewables_vs_components_gap_pp,
    number_of_updates,
    collection_year,
    source_id
from computed
where published_value is not null
