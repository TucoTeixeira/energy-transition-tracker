-- A share target must lie between 0% and 100%. Known anomalies are under investigation (DQ-06),
-- so this warns for now.
{{ config(severity='warn') }}
select country_code, country, renewable_share_target_pct
from {{ ref('stg_ember__targets_share') }}
where is_share_out_of_range
