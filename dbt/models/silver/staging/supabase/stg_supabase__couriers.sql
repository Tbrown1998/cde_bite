-- One row per courier per extract. Couriers have no change column, so every extract
-- lands a full copy; int_couriers__current keeps only the newest copy.
with source as (
    select * from {{ source('supabase', 'couriers') }}
)

select
    {{ clean_id('courier_id') }} as courier_id,
    {{ clean_name('full_name') }} as full_name,
    {{ phone_digits('phone_number') }} as phone_digits,
    {{ phone_extension('phone_number') }} as phone_extension,
    initcap({{ clean_text('city') }}) as city,
    lower({{ clean_text('vehicle_type') }}) as vehicle_type,
    {{ to_utc('created_at') }} as created_at,
    _dlt_load_id,
    _landing_file,
    _loaded_at
from source
