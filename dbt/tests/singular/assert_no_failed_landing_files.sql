{{ config(severity='warn') }}

-- Landing files whose latest COPY attempt failed (my loader skips a broken file and
-- records it in AUDIT.FILE_LOADS). They're missing from bronze until someone fixes and
-- reloads them, so they show up in every test report until then.
select
    source_name,
    table_name,
    file_name,
    status,
    first_error,
    recorded_at
from {{ source('audit', 'file_loads') }}
qualify
    row_number() over (partition by bronze_table, file_name order by recorded_at desc) = 1
    and status = 'LOAD_FAILED'
