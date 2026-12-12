{#- Small SQL helpers my silver models share, so each cleaning rule lives in one place. -#}

{#- Trimmed text, with empty strings turned into NULL. -#}
{% macro clean_text(column) -%}
    nullif(trim({{ column }}), '')
{%- endmacro %}

{#-
    IDs from every source in one shape: text, trimmed, lower case. Supabase, the S3
    files and the sheets all carry the same uuids, but a sheet typed by hand can add
    spaces or capitals, and a join on IDs must not depend on that.
-#}
{% macro clean_id(column) -%}
    lower(nullif(trim({{ column }}::varchar), ''))
{%- endmacro %}

{#- Person and place names: single spaces, capitalised words ('  ana  SILVA' -> 'Ana Silva'). -#}
{% macro clean_name(column) -%}
    initcap(regexp_replace(nullif(trim({{ column }}), ''), '\\s+', ' '))
{%- endmacro %}

{#- Any timestamp as TIMESTAMP_TZ in UTC. -#}
{% macro to_utc(column) -%}
    convert_timezone('UTC', {{ column }})
{%- endmacro %}

{#-
    Sheet timestamps are text typed by staff in Lisbon time, with no zone, sometimes an
    unpadded hour ('2026-10-03 7:00:00') and sometimes no seconds ('2026-10-05 9:41').
    sheet_local_timestamp pads the hour, adds missing seconds and parses the wall-clock
    time; anything that still doesn't parse becomes NULL (a not_null test catches it).
    lisbon_to_utc then reads that wall-clock time as Lisbon time (summer time included)
    and returns the same instant in UTC.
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

{#- Sheet numbers arrive as text. -#}
{% macro sheet_number(column, scale=2) -%}
    try_to_decimal(trim({{ column }}), 38, {{ scale }})
{%- endmacro %}

{#- Phone numbers: digits only, with any extension ('x123', 'ext. 123') cut off first. -#}
{% macro phone_digits(column) -%}
    nullif(regexp_replace(regexp_replace(trim({{ column }}), '(x|ext\\.?)\\s*[0-9]+$', '', 1, 0, 'i'), '[^0-9]', ''), '')
{%- endmacro %}

{% macro phone_extension(column) -%}
    regexp_substr(trim({{ column }}), '(x|ext\\.?)\\s*([0-9]+)$', 1, 1, 'ie', 2)
{%- endmacro %}
