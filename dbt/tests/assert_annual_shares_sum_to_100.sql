-- Annual shares should add up to 100% (Ember rounding: 0.005 p.p. per source). Warn-only for
-- small systems, mirroring DQ-05 for monthly data.
{{ config(severity='error', warn_if='>0', error_if='>10') }}
select country_code, year, shares_total_pct, total_generation_twh
from {{ ref('fct_renewable_share_annual') }}
where total_generation_twh >= 120          -- = 10 TWh/month, same threshold as DQ-05
  and abs(shares_total_pct - 100) > 0.005 * n_sources + 1e-9
