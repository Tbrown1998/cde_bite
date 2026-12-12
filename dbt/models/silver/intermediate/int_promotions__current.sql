-- Promo codes from the newest copy of the campaigns sheet.
{{ current_version(
    ref('stg_sheets__marketing_campaigns_promos'),
    'campaign_promo_id',
    ['campaign_name', 'promo_code', 'discount_type', 'discount_value', 'min_order_subtotal', 'start_date', 'end_date', 'target_city'],
    full_copy=true
) }}
