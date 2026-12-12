{{ config(severity='warn') }}

-- The contracts sheet repeats each restaurant's name next to its ID. The ID is what I
-- join on; this flags contracts whose name disagrees with Supabase, which would mean
-- someone typed the wrong ID into the sheet.
select
    contracts.contract_id,
    contracts.restaurant_id,
    contracts.restaurant_name_on_contract,
    restaurants.restaurant_name
from {{ ref('int_restaurant_contracts__current') }} as contracts
inner join {{ ref('int_restaurants__versions') }} as restaurants
    on
        contracts.restaurant_id = restaurants.restaurant_id
        and restaurants.is_current
where lower(contracts.restaurant_name_on_contract) != lower(restaurants.restaurant_name)
