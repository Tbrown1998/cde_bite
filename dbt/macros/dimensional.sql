{#- Facts point at the unknown row instead of NULL. -#}
{% macro unknown_key() -%}
    '-1'
{%- endmacro %}

{% macro dim_key(column) -%}
    iff({{ column }} is null, {{ unknown_key() }}, {{ dbt_utils.generate_surrogate_key([column]) }})
{%- endmacro %}

{% macro business_date(column) -%}
    convert_timezone('{{ var("business_timezone") }}', {{ column }})::date
{%- endmacro %}

{% macro date_key(column) -%}
    to_number(to_char({{ business_date(column) }}, 'YYYYMMDD'))
{%- endmacro %}

{% macro business_hour(column) -%}
    hour(convert_timezone('{{ var("business_timezone") }}', {{ column }}))
{%- endmacro %}

{% macro is_peak(column) -%}
    ({{ business_hour(column) }} in ({{ var("peak_hours") | join(", ") }}))
{%- endmacro %}

{#- Incremental watermark on _changed_at. -#}
{% macro last_changed_at() -%}
    {%- if is_incremental() -%}
        (select coalesce(max(_changed_at), {{ beginning_of_time() }}) from {{ this }})
    {%- else -%}
        {{ beginning_of_time() }}
    {%- endif -%}
{%- endmacro %}

{#- Pinned to UTC: a bare ::timestamp_tz literal takes the session time zone. -#}
{% macro beginning_of_time() -%}
    to_timestamp_tz('1900-01-01 00:00:00 +00:00', 'YYYY-MM-DD HH24:MI:SS TZH:TZM')
{%- endmacro %}

{% macro end_of_time() -%}
    to_timestamp_tz('9999-12-31 00:00:00 +00:00', 'YYYY-MM-DD HH24:MI:SS TZH:TZM')
{%- endmacro %}
