-- Fails if a country-month-source appears more than once (would double count generation).
select country_code, month, source, count(*) as n
from {{ ref('stg_ember__generation_monthly') }}
group by all
having count(*) > 1
