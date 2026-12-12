-- Contracts from the newest copy of the sheet. The sheet already holds the history
-- (two contracts per restaurant with effective dates), so this is SCD2 as it comes.
{{ current_version(
    ref('stg_sheets__restaurant_commission_contracts'),
    'contract_id',
    ['restaurant_id', 'commission_rate', 'onboarding_fee', 'effective_from', 'effective_to'],
    full_copy=true
) }}
