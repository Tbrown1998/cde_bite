-- The newest full copy only, so a row deleted at the source drops out here too.
-- The sheet already holds each contract's dates, so its history comes as it is.
select *
from {{ ref('stg_sheets__restaurant_commission_contracts') }}
qualify
    _dlt_load_id = max(_dlt_load_id) over ()
    and row_number() over (partition by contract_id order by _dlt_load_id desc, _loaded_at desc, _landing_file desc) = 1
