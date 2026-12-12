{#-
    Where each model lands.
      prod     the folder's schema as is: SILVER, GOLD, ELEMENTARY, TEST_FAILURES
      dev, ci  the target schema as a prefix: DBT_TOSIN_SILVER, PR_12_GOLD
    So the same code builds side by side copies for development and pull requests,
    and only the production run writes to the schemas Power BI reads.
-#}
{% macro generate_schema_name(custom_schema_name, node) -%}
    {%- if custom_schema_name is none -%}
        {{ target.schema | upper }}
    {%- elif target.name == 'prod' -%}
        {{ custom_schema_name | trim | upper }}
    {%- else -%}
        {{ target.schema | upper }}_{{ custom_schema_name | trim | upper }}
    {%- endif -%}
{%- endmacro %}
