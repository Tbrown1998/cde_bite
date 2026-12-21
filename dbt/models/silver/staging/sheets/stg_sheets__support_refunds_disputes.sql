-- 220 order IDs are upper case or start with '#'; cleaned they all match an order.
with source as (
    select * from {{ source('sheets', 'support_refunds_disputes') }}
),

parsed as (
    select
        *,
        {{ sheet_local_timestamp('created_at') }} as created_local
    from source
)

select
    {{ clean_id('ticket_id') }} as ticket_id,
    lower(nullif(ltrim(trim(order_id), '#'), '')) as order_id,
    {{ lisbon_to_utc('created_local') }} as created_at,
    lower({{ clean_text('reason') }}) as reason,
    lower({{ clean_text('status') }}) as status,
    {{ sheet_number('refund_amount') }} as refund_amount,
    _dlt_load_id,
    _landing_file,
    _loaded_at
from parsed
