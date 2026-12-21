{#-
    Final select of every gold model: casts each column to its contract data_type.
    Falls back to select * at parse time, when columns aren't loaded.
-#}
{% macro contract_columns(from) -%}
    {%- if execute and model.columns -%}
        select
        {%- for name, column in model.columns.items() %}
            cast({{ name }} as {{ column.data_type }}) as {{ name }}{{ "," if not loop.last }}
        {%- endfor %}
        from {{ from }}
    {%- else -%}
        select * from {{ from }}
    {%- endif -%}
{%- endmacro %}
