{{ config(severity='warn') }}

-- Files whose latest COPY failed; they stay out of bronze until fixed and reloaded.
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
