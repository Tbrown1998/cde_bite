{{ config(
    materialized='incremental',
    unique_key='payment_id',
    incremental_strategy='merge',
    on_schema_change='append_new_columns'
) }}

-- One row per payment attempt. A failed first attempt followed by a retry shows as two rows.
with payments as (
    select * from {{ ref('int_payments__current') }}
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
        payments.payment_id,
        payments.order_id,
        {{ date_key('payments.created_at') }} as date_key,
        {{ dim_key('restaurants.city') }} as city_key,
        {{ dim_key('orders.user_id') }} as user_key,
        coalesce(restaurants.restaurant_key, {{ unknown_key() }}) as restaurant_key,
        payments.payment_method,
        payments.payment_status,
        payments.payment_status != 'failed' as is_success,
        payments.attempt_number,
        payments.attempt_number > 1 as is_retry,
        payments.amount,
        payments.currency,
        payments.created_at,
        payments.updated_at,
        payments._changed_at
    from payments
    left join orders
        on payments.order_id = orders.order_id
    left join restaurants
        on
            orders.restaurant_id = restaurants.restaurant_id
            and orders.placed_at >= restaurants.valid_from
            and orders.placed_at < restaurants.valid_to
)

{{ contract_columns('final') }}
