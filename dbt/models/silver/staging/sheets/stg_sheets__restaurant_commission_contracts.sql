-- Fixes the sheet's "restuarant" spelling. commission_pct 20 -> rate 0.20.
with source as (
    select * from {{ source('sheets', 'restuarant_commission_contracts') }}
)

select
    {{ clean_id('contract_id') }} as contract_id,
    {{ clean_id('restaurant_id') }} as restaurant_id,
    {{ clean_text('restaurant_name') }} as restaurant_name_on_contract,
    {{ sheet_number('commission_pct', 4) }} / 100 as commission_rate,
    {{ sheet_number('onboarding_fee') }} as onboarding_fee,
    try_to_date(trim(effective_from)) as effective_from,
    try_to_date(trim(effective_to)) as effective_to,
    _dlt_load_id,
    _landing_file,
    _loaded_at
from source
