-- Restaurants with history (SCD2): one row per version. A fact picks the version that
-- was valid at its event time: valid_from <= time < valid_to.
with final as (
    select
        restaurant_key,
        restaurant_id,
        restaurant_name,
        cuisine_type,
        {{ dim_key('city') }} as city_key,
        city,
        street_address,
        latitude,
        longitude,
        avg_prep_time_mins,
        is_active,
        created_at,
        valid_from,
        valid_to,
        is_current
    from {{ ref('int_restaurants__versions') }}

    union all

    select
        {{ unknown_key() }} as restaurant_key,
        null as restaurant_id,
        'Unknown' as restaurant_name,
        'unknown' as cuisine_type,
        {{ unknown_key() }} as city_key,
        'Unknown' as city,
        null as street_address,
        null as latitude,
        null as longitude,
        null as avg_prep_time_mins,
        null as is_active,
        null as created_at,
        {{ beginning_of_time() }} as valid_from,
        {{ end_of_time() }} as valid_to,
        true as is_current
)

{{ contract_columns('final') }}
