-- One row per order item. Items never change after insert.
with source as (
    select * from {{ source('supabase', 'order_items') }}
)

select
    {{ clean_id('order_item_id') }} as order_item_id,
    {{ clean_id('order_id') }} as order_id,
    {{ clean_text('item_name') }} as item_name,
    lower({{ clean_text('item_category') }}) as item_category,
    quantity::integer as quantity,
    unit_price::number(12, 2) as unit_price,
    line_total::number(12, 2) as line_total,
    {{ to_utc('created_at') }} as created_at,
    _dlt_load_id,
    _landing_file,
    _loaded_at
from source
