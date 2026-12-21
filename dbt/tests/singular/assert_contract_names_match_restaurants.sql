{{ config(severity='warn') }}

-- A name mismatch means someone typed the wrong restaurant ID into the sheet.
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
