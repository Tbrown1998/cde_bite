-- 832 pings arrive twice (upload retries), differing only in received_at. Keep the first;
-- received_at isn't tracked so a retry isn't a change.
{{ current_version(
    ref('stg_bootcamp_s3__driver_gps_pings'),
    'ping_id',
    ['courier_id', 'order_id', 'ping_at', 'latitude', 'longitude', 'speed_kmh',
     'heading_deg', 'accuracy_m', 'courier_status', 'battery_pct'],
    order_by='received_at, _loaded_at'
) }}
