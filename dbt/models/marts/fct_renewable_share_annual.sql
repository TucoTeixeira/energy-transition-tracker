-- Annual renewable share of generation per country (hydro, wind, solar, bioenergy, other
-- renewables), using Ember's published shares. Net imports are excluded (DQ-01).
with gen as (
    select * from {{ ref('stg_ember__generation_yearly') }}
    where source <> 'Net imports'
)

select
    country_code,
    any_value(country)                                                     as country,
    year,
    sum(generation_twh)                                                    as total_generation_twh,
    sum(ember_share_pct) filter (where source in
        ('Hydro', 'Wind', 'Solar', 'Bioenergy', 'Other renewables'))      as renewable_share_pct,
    sum(ember_share_pct) filter (where source in ('Wind', 'Solar'))        as wind_solar_share_pct,
    sum(ember_share_pct)                                                   as shares_total_pct,
    count(*)                                                               as n_sources
from gen
group by country_code, year
