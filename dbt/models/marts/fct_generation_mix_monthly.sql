-- One row per country, month and generating source.
-- "Net imports" is excluded: it is a trade balance, not generation (see fct_net_imports_monthly).
--
-- share: official share, taken from Ember (computed by Ember on unrounded values).
-- share_computed: our own share from the published TWh, which are rounded to 0.01 TWh. Kept as a
-- cross-check; see tests/assert_share_within_rounding_bound.sql and the technical report.
with gen as (
    select * from {{ ref('stg_ember__generation_monthly') }}
    where source <> 'Net imports'
),

totals as (
    select
        country_code,
        month,
        sum(generation_twh) as total_generation_twh,
        count(*)            as n_sources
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
    totals.n_sources,
    -- Below 10 TWh/month, rounding and share inconsistencies in the source are material (DQ-03, DQ-05)
    totals.total_generation_twh < 10                                       as is_small_system,
    coalesce(gen.ember_share_pct / 100,
             gen.generation_twh / nullif(totals.total_generation_twh, 0)) as share,
    gen.ember_share_pct is null                                            as share_is_computed,
    gen.generation_twh / nullif(totals.total_generation_twh, 0)          as share_computed,
    gen.source in ('Solar', 'Wind')                                        as is_variable_renewable,
    gen.source in ('Solar', 'Wind', 'Hydro', 'Bioenergy', 'Other renewables')
                                                                           as is_renewable,
    gen.source in ('Solar', 'Wind', 'Hydro', 'Bioenergy', 'Other renewables', 'Nuclear')
                                                                           as is_clean
from gen
join totals using (country_code, month)
