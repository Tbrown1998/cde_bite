-- The newest version of each payment attempt.
select *
from {{ ref('stg_supabase__payments') }}
qualify row_number() over (partition by payment_id order by updated_at desc, _loaded_at desc) = 1
