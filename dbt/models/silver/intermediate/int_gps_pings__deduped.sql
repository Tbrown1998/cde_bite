-- 832 pings arrive twice (upload retries). Keep the first one received.
select *
from {{ ref('stg_bootcamp_s3__driver_gps_pings') }}
qualify row_number() over (partition by ping_id order by received_at, _loaded_at) = 1
