-- One row per app event. event_properties is a JSON string with cart_value and item_count.
with source as (
    select * from {{ source('bootcamp_s3', 'app_events') }}
),

parsed as (
    select
        *,
        try_parse_json(event_properties::varchar) as properties
    from source
)

select
    {{ clean_id('event_id') }} as event_id,
    {{ clean_id('session_id') }} as session_id,
    {{ clean_id('user_id') }} as user_id,
    {{ clean_id('order_id') }} as order_id,
    {{ clean_id('restaurant_id') }} as restaurant_id,
    lower({{ clean_text('event_name') }}) as event_name,
    {{ to_utc('event_timestamp') }} as event_at,
    {{ to_utc('ingested_at') }} as ingested_at,
    lower({{ clean_text('promo_code') }}) as promo_code,
    lower({{ clean_text('device_platform') }}) as device_platform,
    {{ clean_text('app_version') }} as app_version,
    initcap({{ clean_text('city') }}) as city,
    properties:cart_value::number(12, 2) as cart_value,
    properties:item_count::integer as item_count,
    _source_file as bootcamp_file,
    _dlt_load_id,
    _landing_file,
    _loaded_at
from parsed
