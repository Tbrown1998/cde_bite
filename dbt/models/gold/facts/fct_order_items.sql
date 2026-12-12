{{ config(
    materialized='incremental',
    unique_key='order_item_id',
    incremental_strategy='merge',
    on_schema_change='append_new_columns'
) }}

-- One row per item line of an order. Keys come from the order it belongs to.
with items as (
    select * from {{ ref('int_order_items__current') }}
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
        items.order_item_id,
        items.order_id,
        {{ date_key('orders.placed_at') }} as date_key,
        {{ dim_key('restaurants.city') }} as city_key,
        {{ dim_key('orders.user_id') }} as user_key,
        coalesce(restaurants.restaurant_key, {{ unknown_key() }}) as restaurant_key,
        items.item_name,
        items.item_category,
        items.quantity,
        items.unit_price,
        items.line_total,
        items.created_at,
        items._changed_at
    from items
    left join orders
        on items.order_id = orders.order_id
    left join restaurants
        on
            orders.restaurant_id = restaurants.restaurant_id
            and orders.placed_at >= restaurants.valid_from
            and orders.placed_at < restaurants.valid_to
)

{{ contract_columns('final') }}
