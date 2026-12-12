-- One row per restaurant per extract. int_restaurants__versions turns these into SCD2 history.
with source as (
    select * from {{ source('supabase', 'restaurants') }}
)

select
    {{ clean_id('restaurant_id') }} as restaurant_id,
    {{ clean_text('restaurant_name') }} as restaurant_name,
    {{ clean_text('cuisine_type') }} as cuisine_type,
    initcap({{ clean_text('city') }}) as city,
    {{ clean_text('street_address') }} as street_address,
    latitude::float as latitude,
    longitude::float as longitude,
    avg_prep_time_mins::number(10, 2) as avg_prep_time_mins,
    is_active::boolean as is_active,
    {{ to_utc('created_at') }} as created_at,
    {{ to_utc('updated_at') }} as updated_at,
    _dlt_load_id,
    _landing_file,
    _loaded_at
from source
