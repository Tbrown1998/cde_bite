-- The sheet already holds contract history (effective dates), so this is SCD2 as it comes.
{{ current_version(
    ref('stg_sheets__restaurant_commission_contracts'),
    'contract_id',
    ['restaurant_id', 'commission_rate', 'onboarding_fee', 'effective_from', 'effective_to'],
    full_copy=true
) }}
