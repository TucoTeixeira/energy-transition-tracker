-- Cross-check: for countries without a known problem, the rebuilt target should equal Ember's
-- summary sheet. Warn-only: differences are reviewed and logged in DQ-06.
{{ config(severity='warn') }}
select country_code, country, renewable_share_target_pct, summary_sheet_value, method,
       recorded_as_fraction
from {{ ref('dim_targets_share_2030') }}
where summary_sheet_value is null
   or abs(renewable_share_target_pct - summary_sheet_value) > 0.01
