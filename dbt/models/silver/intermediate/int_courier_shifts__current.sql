-- Shifts from the newest copy of the sheet.
{{ current_version(
    ref('stg_sheets__courier_shifts_incentives'),
    'shift_id',
    ['courier_id', 'city', 'vehicle_type', 'shift_start_at', 'shift_end_at', 'base_hourly_rate', 'peak_bonus_per_order'],
    full_copy=true
) }}
