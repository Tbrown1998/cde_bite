{#-
    Drops PR_<n> and PR_<n>_* in CDEBITE_CI when a PR closes. ci target only.
        dbt run-operation drop_pr_schemas --args '{pr_number: 12}' --target ci
-#}
{% macro drop_pr_schemas(pr_number) %}
    {%- if target.name != 'ci' -%}
        {{ exceptions.raise_compiler_error("drop_pr_schemas only runs with --target ci, not " ~ target.name) }}
    {%- endif -%}
    {%- set number = pr_number | string | trim -%}
    {%- if not number.isdigit() -%}
        {{ exceptions.raise_compiler_error("pr_number must be a number, got " ~ pr_number) }}
    {%- endif -%}

    {%- set prefix = 'PR_' ~ number -%}
    {%- set found = run_query(
        "select schema_name from " ~ target.database ~ ".information_schema.schemata"
        ~ " where schema_name = '" ~ prefix ~ "' or startswith(schema_name, '" ~ prefix ~ "_')"
        ~ " order by schema_name"
    ) -%}
    {%- set schemas = found.columns[0].values() if found else [] -%}

    {%- for schema in schemas -%}
        {%- do run_query("drop schema if exists " ~ target.database ~ "." ~ schema ~ " cascade") -%}
        {{ log("Dropped " ~ target.database ~ "." ~ schema, info=true) }}
    {%- endfor -%}
    {{ log("Pull request " ~ number ~ ": dropped " ~ (schemas | length) ~ " schema(s) in " ~ target.database, info=true) }}
{% endmacro %}
