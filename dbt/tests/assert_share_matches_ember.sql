-- Reconciliation: our computed share should match the share Ember publishes.
-- Warn-only until the first real runs confirm how Ember defines the denominator.
{{ config(severity='warn') }}
select country_code, month, source, round(share * 100, 2) as our_pct, ember_share_pct
from {{ ref('fct_generation_mix_monthly') }}
where ember_share_pct is not null
  and abs(share * 100 - ember_share_pct) > 0.1
