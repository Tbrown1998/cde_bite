{{ config(
    materialized='incremental',
    unique_key='ticket_id',
    incremental_strategy='merge',
    on_schema_change='append_new_columns'
) }}

-- One row per support ticket (refund or dispute).
with refunds as (
    select * from {{ ref('int_refunds__current') }}
    where _changed_at > {{ last_changed_at() }}
),

orders as (
    select * from {{ ref('int_orders__current') }}
),

restaurants as (
    select * from {{ ref('int_restaurants__versions') }}
),

final as (
    select
        refunds.ticket_id,
        refunds.order_id,
        {{ date_key('refunds.created_at') }} as date_key,
        {{ dim_key('restaurants.city') }} as city_key,
        {{ dim_key('orders.user_id') }} as user_key,
        coalesce(restaurants.restaurant_key, {{ unknown_key() }}) as restaurant_key,
        {{ dim_key('orders.courier_id') }} as courier_key,
        refunds.reason,
        refunds.status,
        refunds.status = 'approved' as is_approved,
        refunds.refund_amount,
        refunds.created_at,
        round(datediff('minute', orders.delivered_at, refunds.created_at) / 60, 2) as hours_from_delivery,
        refunds._changed_at
    from refunds
    left join orders
        on refunds.order_id = orders.order_id
    left join restaurants
        on
            orders.restaurant_id = restaurants.restaurant_id
            and orders.placed_at >= restaurants.valid_from
            and orders.placed_at < restaurants.valid_to
)

{{ contract_columns('final') }}
