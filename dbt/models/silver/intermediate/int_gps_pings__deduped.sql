-- One row per ping_id. 832 pings arrive twice, identical except received_at (the app
-- retried the upload); I keep the first one received. Tracked columns leave out
-- received_at, so a retry is not a change.
{{ current_version(
    ref('stg_bootcamp_s3__driver_gps_pings'),
    'ping_id',
    ['courier_id', 'order_id', 'ping_at', 'latitude', 'longitude', 'speed_kmh',
     'heading_deg', 'accuracy_m', 'courier_status', 'battery_pct'],
    order_by='received_at, _loaded_at'
) }}
