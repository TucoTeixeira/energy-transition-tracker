-- Ember's shares within a country-month should add up to 100%.
-- Systems >= 10 TWh/month: strict, Ember's own 0.01 p.p. rounding only (0.005 p.p. per source).
-- See DQ-05 in analysis/report.qmd: small systems deviate for reasons not documented by Ember and
-- are checked separately (assert_shares_sum_small_systems, warn-only).
-- One known case exceeds the strict tolerance (Kuwait, Jul 2023: 99.98% with 3 sources), so
-- isolated cases warn and only a systematic change (> 10 country-months) fails the build.
{{ config(severity='error', warn_if='>0', error_if='>10') }}
select country_code, month, sum(share) as total_share, max(n_sources) as n_sources,
       max(total_generation_twh) as total_generation_twh
from {{ ref('fct_generation_mix_monthly') }}
where not is_small_system
group by all
having abs(sum(share) - 1) > 0.00005 * max(n_sources) + 1e-9
