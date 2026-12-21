with source as (
    select * from {{ source('supabase', 'payments') }}
)

select
    {{ clean_id('payment_id') }} as payment_id,
    {{ clean_id('order_id') }} as order_id,
    lower({{ clean_text('payment_method') }}) as payment_method,
    lower({{ clean_text('payment_status') }}) as payment_status,
    amount::number(12, 2) as amount,
    upper({{ clean_text('currency') }}) as currency,
    {{ clean_text('provider_txn_ref') }} as provider_txn_ref,
    attempt_number::integer as attempt_number,
    {{ to_utc('created_at') }} as created_at,
    {{ to_utc('updated_at') }} as updated_at,
    _dlt_load_id,
    _landing_file,
    _loaded_at
from source
