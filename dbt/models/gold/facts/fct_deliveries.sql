{{ config(
    materialized='incremental',
    unique_key='order_id',
    incremental_strategy='merge',
    on_schema_change='append_new_columns'
) }}

-- One row per order with GPS pings: the courier's trip. Raw pings stay in silver.
with deliveries as (
    select * from {{ ref('int_deliveries__from_pings') }}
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
        deliveries.order_id,
        {{ date_key('coalesce(orders.placed_at, deliveries.first_ping_at)') }} as date_key,
        {{ dim_key('restaurants.city') }} as city_key,
        {{ dim_key('orders.user_id') }} as user_key,
        coalesce(restaurants.restaurant_key, {{ unknown_key() }}) as restaurant_key,
        {{ dim_key('deliveries.courier_id') }} as courier_key,
        deliveries.ping_count,
        deliveries.duplicate_pings_dropped,
        deliveries.first_ping_at,
        deliveries.last_ping_at,
        deliveries.tracked_minutes,
        deliveries.distance_km,
        deliveries.avg_speed_kmh,
        deliveries.min_battery_pct,
        deliveries.worst_accuracy_m,
        deliveries._changed_at
    from deliveries
    left join orders
        on deliveries.order_id = orders.order_id
    left join restaurants
        on
            orders.restaurant_id = restaurants.restaurant_id
            and orders.placed_at >= restaurants.valid_from
            and orders.placed_at < restaurants.valid_to
)

{{ contract_columns('final') }}
