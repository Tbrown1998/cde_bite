-- Each payment attempt's latest status.
{{ current_version(
    ref('stg_supabase__payments'),
    'payment_id',
    ['order_id', 'payment_method', 'payment_status', 'amount', 'currency', 'provider_txn_ref', 'attempt_number'],
    order_by='updated_at desc, _loaded_at desc'
) }}
