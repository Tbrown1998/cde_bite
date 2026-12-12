-- Commission contracts with history (SCD2) straight from the sheet's own dates.
-- The sheet's effective_to is the last day of a contract; valid_to is the day after,
-- so every SCD2 window in gold reads the same way: valid_from <= date < valid_to.
with final as (
    select
        {{ dbt_utils.generate_surrogate_key(['contract_id']) }} as contract_key,
        contract_id,
        restaurant_id,
        commission_rate,
        onboarding_fee,
        effective_from as valid_from,
        dateadd('day', 1, effective_to) as valid_to,
        current_date() >= effective_from and current_date() <= effective_to as is_current
    from {{ ref('int_restaurant_contracts__current') }}

    union all

    select
        {{ unknown_key() }} as contract_key,
        null as contract_id,
        null as restaurant_id,
        null as commission_rate,
        null as onboarding_fee,
        '1900-01-01'::date as valid_from,
        '9999-12-31'::date as valid_to,
        true as is_current
)

{{ contract_columns('final') }}
