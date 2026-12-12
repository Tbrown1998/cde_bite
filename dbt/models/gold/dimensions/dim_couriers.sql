-- Couriers, current state (SCD1), without names or phone numbers.
with final as (
    select
        {{ dbt_utils.generate_surrogate_key(['courier_id']) }} as courier_key,
        courier_id,
        {{ dim_key('city') }} as city_key,
        city,
        vehicle_type,
        created_at as joined_at
    from {{ ref('int_couriers__current') }}

    union all

    select
        {{ unknown_key() }} as courier_key,
        null as courier_id,
        {{ unknown_key() }} as city_key,
        'Unknown' as city,
        'not assigned' as vehicle_type,
        null as joined_at
)

{{ contract_columns('final') }}
