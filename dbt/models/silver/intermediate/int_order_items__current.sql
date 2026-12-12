-- One row per order item (items never change, this only removes extract repeats).
{{ current_version(
    ref('stg_supabase__order_items'),
    'order_item_id',
    ['order_id', 'item_name', 'item_category', 'quantity', 'unit_price', 'line_total'],
    order_by='_loaded_at desc'
) }}
