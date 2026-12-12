-- Support tickets from the newest copy of the sheet.
{{ current_version(
    ref('stg_sheets__support_refunds_disputes'),
    'ticket_id',
    ['order_id', 'created_at', 'reason', 'status', 'refund_amount'],
    full_copy=true
) }}
