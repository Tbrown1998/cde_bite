{% macro clean_text(column) -%}
    nullif(trim({{ column }}), '')
{%- endmacro %}

{#- Hand-typed sheet IDs can carry spaces or capitals. -#}
{% macro clean_id(column) -%}
    lower(nullif(trim({{ column }}::varchar), ''))
{%- endmacro %}

{#- '  ana  SILVA' -> 'Ana Silva' -#}
{% macro clean_name(column) -%}
    initcap(regexp_replace(nullif(trim({{ column }}), ''), '\\s+', ' '))
{%- endmacro %}

{% macro to_utc(column) -%}
    convert_timezone('UTC', {{ column }})
{%- endmacro %}

{#-
    Sheet timestamps are Lisbon wall-clock text, sometimes '7:00:00' or no seconds.
    Unparseable values become NULL and a not_null test catches them.
-#}
{% macro sheet_local_timestamp(column) -%}
    try_to_timestamp_ntz(
        regexp_replace(
            regexp_replace(trim({{ column }}), ' ([0-9]):', ' 0\\1:'),
            '^(.* [0-9]{2}:[0-9]{2})$', '\\1:00'
        ),
        'YYYY-MM-DD HH24:MI:SS'
    )
{%- endmacro %}

{% macro lisbon_to_utc(column) -%}
    convert_timezone(
        'UTC',
        timestamp_tz_from_parts(
            year({{ column }}), month({{ column }}), day({{ column }}),
            hour({{ column }}), minute({{ column }}), second({{ column }}),
            0, '{{ var("business_timezone") }}'
        )
    )
{%- endmacro %}

{% macro sheet_number(column, scale=2) -%}
    try_to_decimal(trim({{ column }}), 38, {{ scale }})
{%- endmacro %}

{#- Digits only, extension ('x123', 'ext. 123') cut off first. -#}
{% macro phone_digits(column) -%}
    nullif(regexp_replace(regexp_replace(trim({{ column }}), '(x|ext\\.?)\\s*[0-9]+$', '', 1, 0, 'i'), '[^0-9]', ''), '')
{%- endmacro %}

{% macro phone_extension(column) -%}
    regexp_substr(trim({{ column }}), '(x|ext\\.?)\\s*([0-9]+)$', 1, 1, 'ie', 2)
{%- endmacro %}
