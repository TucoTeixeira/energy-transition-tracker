-- One row per country, month and source, with the source's share of that month's total.
with gen as (
    select * from {{ ref('stg_ember__generation_monthly') }}
),

totals as (
    select country_code, month, sum(generation_twh) as total_twh
    from gen
    group by all
)

select
    gen.country_code,
    gen.country,
    gen.month,
    gen.source,
    gen.generation_twh,
    totals.total_twh,
    gen.generation_twh / nullif(totals.total_twh, 0)          as share,
    gen.source in ('Solar', 'Wind')                            as is_variable_renewable,
    gen.source in ('Solar', 'Wind', 'Hydro', 'Bioenergy', 'Other Renewables')
                                                               as is_renewable,
    gen.source in ('Solar', 'Wind', 'Hydro', 'Bioenergy', 'Other Renewables', 'Nuclear')
                                                               as is_clean
from gen
join totals using (country_code, month)
