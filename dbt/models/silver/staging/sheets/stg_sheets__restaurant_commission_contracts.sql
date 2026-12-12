-- One row per contract per sheet copy. The sheet (and its bronze table) spell it
-- "restuarant"; from here on it's "restaurant". commission_pct is a percent number
-- (20 means 20 %), so I divide by 100 into a rate.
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
