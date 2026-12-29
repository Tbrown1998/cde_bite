-- One row per event, even if a file is sent twice.
select *
from {{ ref('stg_bootcamp_s3__app_events') }}
qualify row_number() over (partition by event_id order by ingested_at, _loaded_at) = 1
