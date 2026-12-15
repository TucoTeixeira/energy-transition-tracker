{#- Reads every bronze snapshot of a dataset and keeps only the most recent load. -#}
{% macro latest_snapshot(dataset, source='ember') %}
    with snapshots as (
        select * from read_parquet(
            '{{ var("bronze_dir") }}/{{ source }}/{{ dataset }}/load_date=*/data.parquet',
            union_by_name = true
        )
    )
    select * from snapshots
    where _load_date = (select max(_load_date) from snapshots)
{% endmacro %}
