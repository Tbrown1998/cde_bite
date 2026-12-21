{#-
    Current row per key from a staging model that keeps every version.
    full_copy: only rows in the newest copy count, so deleted rows drop out.
    _changed_at only moves when tracked_columns change; full-copy sources re-land every
    row daily, so incremental facts filter on it instead of _loaded_at.
-#}
{% macro current_version(model, key, tracked_columns, order_by='_loaded_at desc', full_copy=false) %}
with versions as (
    select
        *,
        {{ dbt_utils.generate_surrogate_key(tracked_columns) }} as _row_hash
    from {{ model }}
),

change_points as (
    select
        *,

        iff(
            _row_hash is distinct from lag(_row_hash) over (partition by {{ key }} order by _loaded_at, _landing_file),
            _loaded_at,
            null
        ) as _change_point
    from versions
),

stamped as (
    select
        * exclude (_row_hash, _change_point),
        max(_change_point) over (partition by {{ key }}) as _changed_at
    from change_points
)

select *
from stamped
{%- if full_copy %}
where _dlt_load_id = (select max(_dlt_load_id) from {{ model }})
qualify row_number() over (partition by {{ key }} order by _loaded_at desc, _landing_file desc) = 1
{%- else %}
qualify row_number() over (partition by {{ key }} order by {{ order_by }}) = 1
{%- endif %}
{% endmacro %}
