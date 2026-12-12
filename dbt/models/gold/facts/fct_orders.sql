{{ config(
    materialized='incremental',
    unique_key='order_id',
    incremental_strategy='merge',
    on_schema_change='append_new_columns'
) }}

-- One row per order (accumulating snapshot): the row fills in as the order moves from
-- placed to delivered or cancelled, and carries the order's money end to end.
--
-- Incremental: an order's row depends on the order and on its payments, items, refund,
-- GPS pings, courier shift and restaurant contract. Each run rebuilds only the orders
-- where any of those changed since the newest _changed_at already in this table, then
-- merges them in on order_id. A rerun with nothing new changes nothing.

with orders as (
    select * from {{ ref('int_orders__current') }}
),

contracts as (
    select * from {{ ref('int_restaurant_contracts__current') }}
),

payments as (
    select
        order_id,
        count(*) as payment_attempts,
        count_if(payment_status = 'failed') as failed_payment_attempts,
        count_if(payment_status != 'failed') > 0 as is_paid,
        sum(iff(payment_status != 'failed', amount, 0)) as paid_amount,
        max(_changed_at) as _changed_at
    from {{ ref('int_payments__current') }}
    group by order_id
),

items as (
    select
        order_id,
        count(*) as item_lines,
        sum(quantity) as item_quantity,
        max(_changed_at) as _changed_at
    from {{ ref('int_order_items__current') }}
    group by order_id
),

refunds as (
    select
        order_id,
        sum(iff(status = 'approved', refund_amount, 0)) as approved_refund_amount,
        count_if(status = 'pending') > 0 as has_pending_refund,
        max(_changed_at) as _changed_at
    from {{ ref('int_refunds__current') }}
    group by order_id
),

deliveries as (
    select * from {{ ref('int_deliveries__from_pings') }}
),

courier_cost as (
    select * from {{ ref('int_orders__courier_cost') }}
),

changed_orders as (
    select order_id from orders
    where _changed_at > {{ last_changed_at() }}
    union distinct
    select order_id from payments
    where _changed_at > {{ last_changed_at() }}
    union distinct
    select order_id from items
    where _changed_at > {{ last_changed_at() }}
    union distinct
    select order_id from refunds
    where _changed_at > {{ last_changed_at() }}
    union distinct
    select order_id from deliveries
    where _changed_at > {{ last_changed_at() }}
    union distinct
    select order_id from courier_cost
    where _changed_at > {{ last_changed_at() }}
    union distinct
    select orders.order_id
    from orders
    inner join contracts
        on orders.restaurant_id = contracts.restaurant_id
    where contracts._changed_at > {{ last_changed_at() }}
),

joined as (
    select
        orders.*,
        restaurants.restaurant_key,
        restaurants.city as restaurant_city,
        restaurants.avg_prep_time_mins,
        contracts.contract_id,
        coalesce(contracts.commission_rate, 0) as commission_rate,
        coalesce(payments.payment_attempts, 0) as payment_attempts,
        coalesce(payments.failed_payment_attempts, 0) as failed_payment_attempts,
        coalesce(payments.is_paid, false) as is_paid,
        coalesce(payments.paid_amount, 0) as paid_amount,
        coalesce(items.item_lines, 0) as item_lines,
        coalesce(items.item_quantity, 0) as item_quantity,
        coalesce(refunds.approved_refund_amount, 0) as approved_refund_amount,
        coalesce(refunds.has_pending_refund, false) as has_pending_refund,
        deliveries.distance_km,
        coalesce(courier_cost.courier_cost, 0) as courier_cost,
        courier_cost.is_peak_delivery,
        courier_cost.has_shift as courier_had_shift,
        courier_cost.rate_source as courier_rate_source,
        greatest_ignore_nulls(
            orders._changed_at, payments._changed_at, items._changed_at, refunds._changed_at,
            deliveries._changed_at, courier_cost._changed_at, contracts._changed_at
        ) as order_changed_at
    from orders
    inner join changed_orders
        on orders.order_id = changed_orders.order_id
    left join {{ ref('int_restaurants__versions') }} as restaurants
        on
            orders.restaurant_id = restaurants.restaurant_id
            and orders.placed_at >= restaurants.valid_from
            and orders.placed_at < restaurants.valid_to
    left join contracts
        on
            orders.restaurant_id = contracts.restaurant_id
            and {{ business_date('orders.placed_at') }} between contracts.effective_from and contracts.effective_to
    left join payments on orders.order_id = payments.order_id
    left join items on orders.order_id = items.order_id
    left join refunds on orders.order_id = refunds.order_id
    left join deliveries on orders.order_id = deliveries.order_id
    left join courier_cost on orders.order_id = courier_cost.order_id
),

final as (
    select
        -- keys
        order_id,
        {{ date_key('placed_at') }} as date_key,
        {{ dim_key('restaurant_city') }} as city_key,
        {{ dim_key('user_id') }} as user_key,
        coalesce(restaurant_key, {{ unknown_key() }}) as restaurant_key,
        {{ dim_key('contract_id') }} as contract_key,
        {{ dim_key('courier_id') }} as courier_key,
        {{ dim_key('promo_code') }} as promo_key,

        -- status and lifecycle (UTC)
        order_status,
        order_status in ('delivered', 'cancelled') as is_final,
        placed_at,
        preparing_at,
        picked_up_at,
        delivered_at,
        cancelled_at,
        {{ business_hour('placed_at') }} as placed_hour_lisbon,
        {{ is_peak('placed_at') }} as is_peak_order,

        -- where the time went (minutes)
        round(datediff('second', placed_at, preparing_at) / 60, 2) as minutes_to_accept,
        round(datediff('second', preparing_at, picked_up_at) / 60, 2) as minutes_to_prepare,
        round(datediff('second', picked_up_at, delivered_at) / 60, 2) as minutes_in_transit,
        round(datediff('second', placed_at, delivered_at) / 60, 2) as minutes_to_deliver,
        round(datediff('second', preparing_at, picked_up_at) / 60 - avg_prep_time_mins, 2) as prep_minutes_over_promise,
        distance_km,
        delivery_latitude,
        delivery_longitude,

        -- items and payments
        item_lines,
        item_quantity,
        payment_attempts,
        failed_payment_attempts,
        is_paid,
        paid_amount,

        -- money (EUR)
        subtotal_amount,
        delivery_fee,
        discount_amount,
        total_amount,
        commission_rate,
        iff(order_status = 'delivered', round(subtotal_amount * commission_rate, 2), 0) as commission_amount,
        courier_cost,
        coalesce(is_peak_delivery, false) as is_peak_delivery,
        coalesce(courier_had_shift, false) as courier_had_shift,
        courier_rate_source,
        approved_refund_amount,
        has_pending_refund,
        -- CDEBite's take minus what the order cost CDEBite. Open orders have no margin yet.
        case
            when order_status = 'delivered'
                then commission_amount + delivery_fee - discount_amount - courier_cost - approved_refund_amount
            when order_status = 'cancelled'
                then -approved_refund_amount
        end as net_contribution_margin,

        order_changed_at as _changed_at
    from joined
)

{{ contract_columns('final') }}
