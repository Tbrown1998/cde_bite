-- Every order must find the restaurant contract valid on the day it was placed;
-- without one its commission would silently be 0.
select order_id
from {{ ref('fct_orders') }}
where contract_key = '-1'
