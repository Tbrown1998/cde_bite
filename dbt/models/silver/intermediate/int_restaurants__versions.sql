-- SCD2: a new version only when a tracked column changes. The first version starts at
-- 1900-01-01 because orders predate my first extract and must still find the restaurant.
with versions as (
    select
        *,
        {{ dbt_utils.generate_surrogate_key([
            'restaurant_name', 'cuisine_type', 'city', 'street_address',
            'latitude', 'longitude', 'avg_prep_time_mins', 'is_active'
        ]) }} as _row_hash
    from {{ ref('stg_supabase__restaurants') }}
),

flagged as (
    select
        *,
        lag(_row_hash) over (
            partition by restaurant_id order by updated_at, _loaded_at, _landing_file
        ) as previous_hash
    from versions
),

changes as (
    select *
    from flagged
    where previous_hash is null or _row_hash != previous_hash
),

windowed as (
    select
        *,
        iff(
            row_number() over (partition by restaurant_id order by updated_at, _loaded_at) = 1,
            {{ beginning_of_time() }},
            updated_at
        ) as valid_from
    from changes
)

select
    {{ dbt_utils.generate_surrogate_key(['restaurant_id', 'valid_from']) }} as restaurant_key,
    restaurant_id,
    restaurant_name,
    cuisine_type,
    city,
    street_address,
    latitude,
    longitude,
    avg_prep_time_mins,
    is_active,
    created_at,
    updated_at,
    valid_from,
    coalesce(
        lead(valid_from) over (partition by restaurant_id order by valid_from),
        {{ end_of_time() }}
    ) as valid_to,
    valid_to = {{ end_of_time() }} as is_current,
    _loaded_at as _changed_at
from windowed
