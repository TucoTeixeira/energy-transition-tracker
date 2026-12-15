-- Final share targets must lie in (0, 100]. Strict: a failure stops the pipeline (DQ-06).
select country_code, country, renewable_share_target_pct, published_value, method
from {{ ref('dim_targets_share_2030') }}
where renewable_share_target_pct <= 0 or renewable_share_target_pct > 100
