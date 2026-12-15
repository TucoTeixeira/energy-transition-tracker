select * from {{ ref('stg_ember__generation_monthly') }} where generation_twh < 0
