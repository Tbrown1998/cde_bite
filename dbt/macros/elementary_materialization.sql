{#- Lets Elementary record failing-row samples for every test (dbt 1.8+ needs the root project to opt in). -#}
{% materialization test, adapter='snowflake' %}
    {{ return(elementary.materialization_test_snowflake()) }}
{% endmaterialization %}
