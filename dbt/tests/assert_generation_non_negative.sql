-- Generation from a real source can never be negative ("Net imports" is excluded upstream).
select * from {{ ref('fct_generation_mix_monthly') }} where generation_twh < 0
