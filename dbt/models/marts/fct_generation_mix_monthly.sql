-- One row per country, month and generating source, with the source's share of total generation.
-- "Net imports" is excluded: it is a trade balance, not generation (see fct_net_imports_monthly).
with gen as (
    select * from {{ ref('stg_ember__generation_monthly') }}
    where source <> 'Net imports'
),

totals as (
    select country_code, month, sum(generation_twh) as total_generation_twh
    from gen
    group by all
)

select
    gen.country_code,
    gen.country,
    gen.month,
    gen.source,
    gen.generation_twh,
    totals.total_generation_twh,
    gen.generation_twh / nullif(totals.total_generation_twh, 0) as share,
    gen.ember_share_pct,
    gen.source in ('Solar', 'Wind')                              as is_variable_renewable,
    gen.source in ('Solar', 'Wind', 'Hydro', 'Bioenergy', 'Other renewables')
                                                                 as is_renewable,
    gen.source in ('Solar', 'Wind', 'Hydro', 'Bioenergy', 'Other renewables', 'Nuclear')
                                                                 as is_clean
from gen
join totals using (country_code, month)
