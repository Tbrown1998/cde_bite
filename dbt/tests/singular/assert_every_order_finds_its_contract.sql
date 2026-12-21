-- Without a contract the commission would silently be 0.
select order_id
from {{ ref('fct_orders') }}
where contract_key = '-1'
