-- Customers, current state (SCD1). Names, emails and phone numbers stay in silver:
-- the REPORTER role (Power BI) reads gold only, so personal data never reaches a report.
with final as (
    select
        {{ dbt_utils.generate_surrogate_key(['user_id']) }} as user_key,
        user_id,
        {{ dim_key('city') }} as city_key,
        city,
        signup_at,
        {{ date_key('signup_at') }} as signup_date_key,
        account_status,
        email_domain,
        phone_extension is not null as has_phone_extension
    from {{ ref('int_users__current') }}

    union all

    select
        {{ unknown_key() }} as user_key,
        null as user_id,
        {{ unknown_key() }} as city_key,
        'Unknown' as city,
        null as signup_at,
        null as signup_date_key,
        'unknown' as account_status,
        null as email_domain,
        null as has_phone_extension
)

{{ contract_columns('final') }}
