-- The cities CDEBite operates in, from every source that names a city.
-- One spelling per city for every fact, and the place to add regions later.
with cities as (
    select city from {{ ref('int_users__current') }}
    union distinct
    select city from {{ ref('int_restaurants__versions') }}
    union distinct
    select city from {{ ref('int_couriers__current') }}
    union distinct
    select city from {{ ref('int_app_events__deduped') }}
    union distinct
    select city from {{ ref('int_courier_shifts__current') }}
    union distinct
    select target_city as city from {{ ref('int_promotions__current') }}
),

final as (
    select
        {{ dbt_utils.generate_surrogate_key(['city']) }} as city_key,
        city as city_name,
        'Portugal' as country_name
    from cities
    where city is not null

    union all

    select
        {{ unknown_key() }} as city_key,
        'Unknown' as city_name,
        'Unknown' as country_name
)

{{ contract_columns('final') }}
