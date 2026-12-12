-- An order's item lines must add up to its subtotal.
select
    orders.order_id,
    orders.subtotal_amount,
    sum(items.line_total) as items_total
from {{ ref('int_orders__current') }} as orders
inner join {{ ref('int_order_items__current') }} as items
    on orders.order_id = items.order_id
group by orders.order_id, orders.subtotal_amount
having sum(items.line_total) != orders.subtotal_amount
