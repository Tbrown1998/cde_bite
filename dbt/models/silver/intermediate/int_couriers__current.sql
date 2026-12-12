-- Couriers from the newest full copy.
{{ current_version(
    ref('stg_supabase__couriers'),
    'courier_id',
    ['full_name', 'phone_digits', 'phone_extension', 'city', 'vehicle_type', 'created_at'],
    full_copy=true
) }}
