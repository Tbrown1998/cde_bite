{#-
    Elementary replaces dbt's test materialization on Snowflake so it can save the failed
    row count and a sample of failing rows for every test, not only its own. dbt 1.8+
    only lets a package do that when the root project asks for it, which is this file.
-#}
{% materialization test, adapter='snowflake' %}
    {{ return(elementary.materialization_test_snowflake()) }}
{% endmaterialization %}
