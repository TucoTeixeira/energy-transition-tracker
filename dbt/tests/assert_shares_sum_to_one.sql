-- Shares within a country-month must add up to 1 (tolerance for floating point).
select country_code, month, sum(share) as total_share
from {{ ref('fct_generation_mix_monthly') }}
group by all
having abs(sum(share) - 1) > 1e-6
