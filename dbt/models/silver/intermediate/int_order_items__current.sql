-- One row per order line. Lines are never edited, so this only drops repeats.
select *
from {{ ref('stg_supabase__order_items') }}
qualify row_number() over (partition by order_item_id order by _loaded_at desc) = 1
