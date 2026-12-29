-- The newest version of each user.
select *
from {{ ref('stg_supabase__users') }}
qualify row_number() over (partition by user_id order by updated_at desc, _loaded_at desc) = 1
