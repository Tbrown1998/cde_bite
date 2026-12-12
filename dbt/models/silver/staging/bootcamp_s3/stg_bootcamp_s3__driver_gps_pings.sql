-- One row per GPS ping as received. Retries repeat a ping_id with a later received_at;
-- int_gps_pings__deduped keeps the first one.
with source as (
    select * from {{ source('bootcamp_s3', 'driver_gps_pings') }}
)

select
    {{ clean_id('ping_id') }} as ping_id,
    {{ clean_id('courier_id') }} as courier_id,
    {{ clean_id('order_id') }} as order_id,
    {{ to_utc('ping_timestamp') }} as ping_at,
    {{ to_utc('received_at') }} as received_at,
    latitude::float as latitude,
    longitude::float as longitude,
    speed_kmh::float as speed_kmh,
    heading_deg::float as heading_deg,
    accuracy_m::float as accuracy_m,
    lower({{ clean_text('courier_status') }}) as courier_status,
    battery_pct::float as battery_pct,
    _source_file as bootcamp_file,
    _dlt_load_id,
    _landing_file,
    _loaded_at
from source
