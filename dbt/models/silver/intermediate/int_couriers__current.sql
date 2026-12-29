-- The newest full copy only, so a row deleted at the source drops out here too.
select *
from {{ ref('stg_supabase__couriers') }}
qualify
    _dlt_load_id = max(_dlt_load_id) over ()
    and row_number() over (partition by courier_id order by _dlt_load_id desc, _loaded_at desc, _landing_file desc) = 1
