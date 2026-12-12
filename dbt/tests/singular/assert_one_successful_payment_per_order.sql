-- No order may be paid twice. Returns the orders with more than one successful attempt.
select
    order_id,
    count_if(is_success) as successful_attempts
from {{ ref('fct_payments') }}
group by order_id
having count_if(is_success) > 1
