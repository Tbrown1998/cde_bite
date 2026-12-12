-- One row per order per extract. An order lands again each time its status moves.
with source as (
    select * from {{ source('supabase', 'orders') }}
)

select
    {{ clean_id('order_id') }} as order_id,
    {{ clean_id('user_id') }} as user_id,
    {{ clean_id('restaurant_id') }} as restaurant_id,
    {{ clean_id('courier_id') }} as courier_id,
    delivery_latitude::float as delivery_latitude,
    delivery_longitude::float as delivery_longitude,
    -- 10 raw spellings of 5 codes: trim and lower case so they join to the promos sheet
    lower({{ clean_text('promo_code') }}) as promo_code,
    lower({{ clean_text('order_status') }}) as order_status,
    subtotal_amount::number(12, 2) as subtotal_amount,
    delivery_fee::number(12, 2) as delivery_fee,
    discount_amount::number(12, 2) as discount_amount,
    total_amount::number(12, 2) as total_amount,
    {{ to_utc('placed_at') }} as placed_at,
    {{ to_utc('preparing_at') }} as preparing_at,
    {{ to_utc('picked_up_at') }} as picked_up_at,
    {{ to_utc('delivered_at') }} as delivered_at,
    {{ to_utc('cancelled_at') }} as cancelled_at,
    {{ to_utc('updated_at') }} as updated_at,
    _dlt_load_id,
    _landing_file,
    _loaded_at
from source
