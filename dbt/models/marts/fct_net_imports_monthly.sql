-- Monthly electricity trade balance per country. Positive = net importer, negative = net exporter.
select
    country_code,
    country,
    month,
    generation_twh               as net_imports_twh,
    generation_twh < 0           as is_net_exporter
from {{ ref('stg_ember__generation_monthly') }}
where source = 'Net imports'
