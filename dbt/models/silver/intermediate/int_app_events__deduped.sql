-- Guards against a re-sent file doubling events.
{{ current_version(
    ref('stg_bootcamp_s3__app_events'),
    'event_id',
    ['session_id', 'user_id', 'order_id', 'restaurant_id', 'event_name', 'event_at',
     'promo_code', 'device_platform', 'app_version', 'city', 'cart_value', 'item_count'],
    order_by='ingested_at, _loaded_at'
) }}
