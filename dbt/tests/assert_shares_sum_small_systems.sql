-- Small systems (< 10 TWh/month): flag country-months whose Ember shares sum outside 99-101%,
-- the tolerance used by the World Bank DIME team for the same data. Warn-only (DQ-05).
{{ config(severity='warn') }}
select country_code, month, round(sum(share) * 100, 2) as total_share_pct,
       max(total_generation_twh) as total_generation_twh
from {{ ref('fct_generation_mix_monthly') }}
where is_small_system
group by all
having abs(sum(share) - 1) > 0.01
