-- One row per order that has GPS pings: how the courier's trip went.
-- Distance adds up the straight-line (haversine) distance between consecutive pings.
with pings as (
    select *
    from {{ ref('int_gps_pings__deduped') }}
    where order_id is not null
),

received as (
    -- every ping as received, retries included, to count what the dedup dropped
    select
        order_id,
        count(*) as pings_received
    from {{ ref('stg_bootcamp_s3__driver_gps_pings') }}
    where order_id is not null
    group by order_id
),

steps as (
    select
        *,
        lag(latitude) over (partition by order_id order by ping_at, ping_id) as previous_latitude,
        lag(longitude) over (partition by order_id order by ping_at, ping_id) as previous_longitude
    from pings
),

per_order as (
    select
        order_id,
        max(courier_id) as courier_id,
        count(*) as ping_count,
        min(ping_at) as first_ping_at,
        max(ping_at) as last_ping_at,
        sum(
            iff(previous_latitude is null, 0, haversine(previous_latitude, previous_longitude, latitude, longitude))
        ) as distance_km,
        avg(speed_kmh) as avg_speed_kmh,
        min(battery_pct) as min_battery_pct,
        max(accuracy_m) as worst_accuracy_m,
        max(_changed_at) as _changed_at
    from steps
    group by order_id
)

select
    per_order.order_id,
    per_order.courier_id,
    per_order.ping_count,
    received.pings_received - per_order.ping_count as duplicate_pings_dropped,
    per_order.first_ping_at,
    per_order.last_ping_at,
    round(datediff('second', per_order.first_ping_at, per_order.last_ping_at) / 60, 2) as tracked_minutes,
    round(per_order.distance_km, 3) as distance_km,
    round(per_order.avg_speed_kmh, 2) as avg_speed_kmh,
    per_order.min_battery_pct,
    per_order.worst_accuracy_m,
    per_order._changed_at
from per_order
inner join received
    on per_order.order_id = received.order_id
