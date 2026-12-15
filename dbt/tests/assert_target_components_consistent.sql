-- Where a vintage has both a "Renewables" record and its components, they must agree within
-- 1 p.p. (HUN: 42 vs 41.89). A larger gap means the rebuild rule picked the wrong units.
select * from {{ ref('dim_targets_share_2030') }}
where renewables_vs_components_gap_pp > 1
