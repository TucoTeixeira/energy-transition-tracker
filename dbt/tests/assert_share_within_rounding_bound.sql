-- Our share is computed from TWh values published rounded to 0.01 (error <= 0.005 each).
-- For share g/T the worst-case error is 100 * (0.005/T + g * 0.005 * n / T^2) percentage points
-- (n = number of sources in T), plus 0.01 p.p. for Ember rounding its own share.
-- Rows beyond that bound cannot be explained by rounding. A handful is tolerated (warn);
-- more than 50 means something changed upstream and the build fails.
{{ config(severity='error', warn_if='>0', error_if='>50') }}

select country_code, month, source, generation_twh, total_generation_twh,
       round(share_computed * 100, 3) as our_pct,
       round(share * 100, 3)          as ember_pct
from {{ ref('fct_generation_mix_monthly') }}
where not share_is_computed
  and total_generation_twh > 0
  and abs(share_computed - share) * 100
      > 100 * (0.005 / total_generation_twh
               + generation_twh * 0.005 * n_sources / (total_generation_twh * total_generation_twh))
        + 0.01
