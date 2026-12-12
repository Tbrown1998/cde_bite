-- One row per shift per sheet copy. Sheet cells are text: times are Lisbon local with
-- unpadded hours, rates are numbers as text.
with source as (
    select * from {{ source('sheets', 'courier_shifts_incentives') }}
),

parsed as (
    select
        *,
        {{ sheet_local_timestamp('shift_start_ts') }} as shift_start_local,
        {{ sheet_local_timestamp('shift_end_ts') }} as shift_end_local
    from source
)

select
    {{ clean_id('shift_id') }} as shift_id,
    {{ clean_id('courier_id') }} as courier_id,
    initcap({{ clean_text('city') }}) as city,
    lower({{ clean_text('vehicle_type') }}) as vehicle_type,
    {{ lisbon_to_utc('shift_start_local') }} as shift_start_at,
    {{ lisbon_to_utc('shift_end_local') }} as shift_end_at,
    {{ sheet_number('base_hourly_rate') }} as base_hourly_rate,
    {{ sheet_number('peak_bonus_per_order') }} as peak_bonus_per_order,
    _dlt_load_id,
    _landing_file,
    _loaded_at
from parsed
