-- The newest version of each order.
select *
from {{ ref('stg_supabase__orders') }}
qualify row_number() over (partition by order_id order by updated_at desc, _loaded_at desc) = 1
