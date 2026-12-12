-- One row per user per extract. Every version is kept; int_users__current picks the latest.
with source as (
    select * from {{ source('supabase', 'users') }}
)

select
    {{ clean_id('user_id') }} as user_id,
    {{ clean_name('full_name') }} as full_name,
    lower({{ clean_text('email') }}) as email,
    split_part(lower({{ clean_text('email') }}), '@', 2) as email_domain,
    {{ phone_digits('phone_number') }} as phone_digits,
    {{ phone_extension('phone_number') }} as phone_extension,
    initcap({{ clean_text('city') }}) as city,
    {{ to_utc('signup_at') }} as signup_at,
    lower({{ clean_text('account_status') }}) as account_status,
    {{ to_utc('updated_at') }} as updated_at,
    _dlt_load_id,
    _landing_file,
    _loaded_at
from source
