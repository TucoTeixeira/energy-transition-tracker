-- Final 2030 renewable share targets used by the analysis (DQ-06), with provenance.
select
    t.country_code,
    w.country,
    round(t.renewable_share_target_pct, 2)        as renewable_share_target_pct,
    t.published_value,
    t.fraction_fix,
    t.renewables_vs_components_gap_pp,
    t.method,
    w.renewable_share_target_pct                  as summary_sheet_value,
    coalesce(r.status, 'ok')                      as review_status,
    r.note                                        as review_note,
    t.collection_year,
    s.source_name,
    s.publisher,
    s.link                                        as source_link
from {{ ref('int_targets_share_2030') }} t
left join {{ ref('stg_ember__targets_share') }} w using (country_code)
left join {{ ref('target_reviews') }} r using (country_code)
left join {{ ref('stg_ember__targets_sources') }} s using (source_id)
