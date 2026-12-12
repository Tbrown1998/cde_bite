-- Gold must carry every euro silver has: the order, payment, item and refund totals in
-- the facts add up to the same totals in the current silver rows. A row lost or doubled
-- by a join or a merge shows up here even when the row counts happen to match.
with gold as (
    select
        'orders total_amount' as measure,
        sum(total_amount) as amount
    from {{ ref('fct_orders') }}
    union all
    select
        'payments amount' as measure,
        sum(amount) as amount
    from {{ ref('fct_payments') }}
    union all
    select
        'order items line_total' as measure,
        sum(line_total) as amount
    from {{ ref('fct_order_items') }}
    union all
    select
        'refunds refund_amount' as measure,
        sum(refund_amount) as amount
    from {{ ref('fct_refunds') }}
),

silver as (
    select
        'orders total_amount' as measure,
        sum(total_amount) as amount
    from {{ ref('int_orders__current') }}
    union all
    select
        'payments amount' as measure,
        sum(amount) as amount
    from {{ ref('int_payments__current') }}
    union all
    select
        'order items line_total' as measure,
        sum(line_total) as amount
    from {{ ref('int_order_items__current') }}
    union all
    select
        'refunds refund_amount' as measure,
        sum(refund_amount) as amount
    from {{ ref('int_refunds__current') }}
)

select
    gold.measure,
    gold.amount as gold_amount,
    silver.amount as silver_amount
from gold
inner join silver
    on gold.measure = silver.measure
where coalesce(gold.amount, 0) != coalesce(silver.amount, 0)
