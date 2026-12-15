-- Shares within a country-month must add up to 100%. Ember rounds each share to 0.01 p.p.,
-- so allow 0.005 p.p. per source.
select country_code, month, sum(share) as total_share, max(n_sources) as n_sources
from {{ ref('fct_generation_mix_monthly') }}
group by all
having abs(sum(share) - 1) > 0.00005 * max(n_sources) + 1e-9
