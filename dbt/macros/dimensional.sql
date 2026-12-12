{#- Helpers for the star schema: date keys, peak hours and the unknown member. -#}

{#- The key every dimension uses for its "unknown" row. Facts point here instead of NULL. -#}
{% macro unknown_key() -%}
    '-1'
{%- endmacro %}

{#- Surrogate key of a natural key, or the unknown key when the natural key is missing. -#}
{% macro dim_key(column) -%}
    iff({{ column }} is null, {{ unknown_key() }}, {{ dbt_utils.generate_surrogate_key([column]) }})
{%- endmacro %}

{#- A timestamp's local date in Lisbon. -#}
{% macro business_date(column) -%}
    convert_timezone('{{ var("business_timezone") }}', {{ column }})::date
{%- endmacro %}

{#- Integer date key (YYYYMMDD) of a timestamp's Lisbon date, matching dim_date. -#}
{% macro date_key(column) -%}
    to_number(to_char({{ business_date(column) }}, 'YYYYMMDD'))
{%- endmacro %}

{#- Hour of day (0 to 23) in Lisbon. -#}
{% macro business_hour(column) -%}
    hour(convert_timezone('{{ var("business_timezone") }}', {{ column }}))
{%- endmacro %}

{#- True when a timestamp falls in a peak hour (var peak_hours in dbt_project.yml). -#}
{% macro is_peak(column) -%}
    ({{ business_hour(column) }} in ({{ var("peak_hours") | join(", ") }}))
{%- endmacro %}

{#-
    Watermark for my incremental facts: the newest _changed_at already in the table.
    On the first run (or a full refresh) everything is newer than 1900.
-#}
{% macro last_changed_at() -%}
    {%- if is_incremental() -%}
        (select coalesce(max(_changed_at), {{ beginning_of_time() }}) from {{ this }})
    {%- else -%}
        {{ beginning_of_time() }}
    {%- endif -%}
{%- endmacro %}

{#-
    Open-ended ends of a validity window, pinned to UTC. A bare '1900-01-01'::timestamp_tz
    takes the session time zone (America/Los_Angeles unless the account says otherwise),
    so the same literal would mean a different instant for different users.
-#}
{% macro beginning_of_time() -%}
    to_timestamp_tz('1900-01-01 00:00:00 +00:00', 'YYYY-MM-DD HH24:MI:SS TZH:TZM')
{%- endmacro %}

{% macro end_of_time() -%}
    to_timestamp_tz('9999-12-31 00:00:00 +00:00', 'YYYY-MM-DD HH24:MI:SS TZH:TZM')
{%- endmacro %}
