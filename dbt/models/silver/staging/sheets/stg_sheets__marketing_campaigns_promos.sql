-- One row per promo code per sheet copy. Codes come in mixed case; target_city 'ALL'
-- means every city, which I store as NULL.
with source as (
    select * from {{ source('sheets', 'marketing_campaigns_promos') }}
)

select
    {{ clean_id('campaign_promo_id') }} as campaign_promo_id,
    {{ clean_text('campaign_name') }} as campaign_name,
    lower({{ clean_text('promo_code') }}) as promo_code,
    lower({{ clean_text('discount_type') }}) as discount_type,
    {{ sheet_number('discount_value') }} as discount_value,
    {{ sheet_number('min_order_subtotal') }} as min_order_subtotal,
    try_to_date(trim(start_date)) as start_date,
    try_to_date(trim(end_date)) as end_date,
    iff(upper(trim(target_city)) = 'ALL', null, initcap({{ clean_text('target_city') }})) as target_city,
    _dlt_load_id,
    _landing_file,
    _loaded_at
from source
