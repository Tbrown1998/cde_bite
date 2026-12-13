-- A failure drill switch, not a data rule. In every normal run it returns nothing.
-- A cdebite_daily run triggered with drill = failing_test sets the dbt var cdebite_drill,
-- and then this test fails on a few real silver refunds. That shows what any failing test
-- on int_refunds__current does in production: dbt skips the gold models built from it
-- (fct_refunds and fct_orders keep their last good version), the failing rows land in
-- the test_failures schema, and Airflow posts the failure to Slack.
{{ config(severity='error') }}

select
    ticket_id,
    order_id
from {{ ref('int_refunds__current') }}
where '{{ var("cdebite_drill", "") }}' = 'failing_test'
order by ticket_id
limit 3
