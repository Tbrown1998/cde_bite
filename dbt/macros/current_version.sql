{#-
    The current row per key from a staging model that keeps every version.

    model            a ref() to the staging model
    key              its natural key column
    tracked_columns  the business columns; a change in any of them is a new version
    order_by         how to pick the latest row of a key
    full_copy        true for sources that land a full copy each extract (couriers and the
                     sheets): only rows in the newest copy count, so a deleted row drops out

    It also adds _changed_at: when the current content of the row first reached bronze.
    My incremental facts filter on it instead of _loaded_at. A full-copy source re-lands
    every row each day, and _loaded_at would make every row look new on every run;
    _changed_at only moves when a value really changes.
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
        -- the first load of a key, or a load whose content differs from the load before it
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
