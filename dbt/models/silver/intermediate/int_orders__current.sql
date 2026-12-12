-- Each order's latest status and amounts.
{{ current_version(
    ref('stg_supabase__orders'),
    'order_id',
    ['user_id', 'restaurant_id', 'courier_id', 'delivery_latitude', 'delivery_longitude', 'promo_code', 'order_status',
     'subtotal_amount', 'delivery_fee', 'discount_amount', 'total_amount',
     'placed_at', 'preparing_at', 'picked_up_at', 'delivered_at', 'cancelled_at'],
    order_by='updated_at desc, _loaded_at desc'
) }}
