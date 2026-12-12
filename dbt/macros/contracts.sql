{#-
    The last select of every gold model. It casts each column to the data_type in the
    model's YAML, so the types a report sees are written down in one place (the contract)
    and the SQL can't drift away from them.

    from    the CTE that holds the finished rows

    dbt then checks the result against the contract before it builds the table: a column
    that's missing, extra or renamed stops the build. A value that can't be cast (text in a
    money column) fails the query, so bad data can't slip in as NULL either.
    While dbt parses (execute is false) the columns aren't loaded yet, so it reads select *.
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
