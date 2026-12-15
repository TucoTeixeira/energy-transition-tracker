-- Distance to each country's 2030 renewable share target (exploratory, no forecast yet).
-- required pace = (target - latest share) / (2030 - latest year), in p.p. per year
-- historical pace = OLS slope of the renewable share over the last 5 years with data
-- Only complete years are used (var last_complete_year): a year still being published would show
-- an artificial drop (same issue as DQ-04 for months).
{% set window_years = 5 %}
with annual as (
    select * from {{ ref('fct_renewable_share_annual') }}
    where renewable_share_pct is not null
      and year <= {{ var('last_complete_year') }}
),

latest_year as (
    select country_code, max(year) as latest_year from annual group by country_code
),

recent as (
    select a.*
    from annual a
    join latest_year l using (country_code)
    where a.year > l.latest_year - {{ window_years }}
),

trend as (
    select
        country_code,
        count(*)                                           as n_years,
        regr_slope(renewable_share_pct, year)              as historical_pace_pp_per_year,
        regr_r2(renewable_share_pct, year)                 as trend_r2,
        regr_count(renewable_share_pct, year)              as n,  -- for the slope's standard error
        regr_syy(renewable_share_pct, year)                as syy,
        regr_sxy(renewable_share_pct, year)                as sxy,
        regr_sxx(renewable_share_pct, year)                as sxx
    from recent
    group by country_code
)

select
    t.country_code,
    tg.country,
    l.latest_year,
    a.renewable_share_pct                                  as latest_share_pct,
    a.wind_solar_share_pct                                 as latest_wind_solar_share_pct,
    a.total_generation_twh                                 as latest_generation_twh,
    tg.renewable_share_target_pct                          as target_2030_pct,
    tg.renewable_share_target_pct - a.renewable_share_pct  as gap_pp,
    (tg.renewable_share_target_pct - a.renewable_share_pct)
        / nullif(2030 - l.latest_year, 0)                  as required_pace_pp_per_year,
    t.historical_pace_pp_per_year,
    case when t.n > 2 and t.sxx > 0
         then sqrt(greatest(t.syy - t.sxy * t.sxy / t.sxx, 0) / (t.n - 2)) / sqrt(t.sxx)
    end                                                    as historical_pace_se,
    t.trend_r2,
    t.n_years,
    case
        when tg.renewable_share_target_pct <= a.renewable_share_pct then 'already_met'
        when t.historical_pace_pp_per_year >= (tg.renewable_share_target_pct - a.renewable_share_pct)
                                              / nullif(2030 - l.latest_year, 0)
            then 'on_pace'
        else 'behind_pace'
    end                                                    as status_at_historical_pace
from trend t
join latest_year l using (country_code)
join annual a on a.country_code = t.country_code and a.year = l.latest_year
join {{ ref('dim_targets_share_2030') }} tg on tg.country_code = t.country_code
where tg.review_status = 'ok'
