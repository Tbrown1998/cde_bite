-- Each user's latest version.
{{ current_version(
    ref('stg_supabase__users'),
    'user_id',
    ['full_name', 'email', 'phone_digits', 'phone_extension', 'city', 'signup_at', 'account_status'],
    order_by='updated_at desc, _loaded_at desc'
) }}
