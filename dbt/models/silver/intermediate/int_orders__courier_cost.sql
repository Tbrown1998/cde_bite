-- What each delivered order cost in courier pay.
--
-- A courier is paid an hourly base rate for the shift plus a bonus per order delivered
-- in a peak hour. Shifts aren't linked to orders in any source, so I match each
-- delivered order to the courier's shift that covers its delivery time, then:
--   base pay share  = shift hours x hourly rate / orders delivered in that shift
--   peak bonus      = the shift's bonus, if delivered in a peak hour (var peak_hours)
-- An order delivered outside every shift of its courier gets cost 0 and is flagged
-- (has_shift = false); a warn-level test counts them.
with delivered as (
    select
        order_id,
        courier_id,
        delivered_at,
        _changed_at
    from {{ ref('int_orders__current') }}
    where delivered_at is not null and courier_id is not null
),

shifts as (
    select * from {{ ref('int_courier_shifts__current') }}
),

matched as (
    select
        delivered.order_id,
        delivered.courier_id,
        delivered.delivered_at,
        shifts.shift_id,
        shifts.shift_start_at,
        shifts.shift_end_at,
        shifts.base_hourly_rate,
        shifts.peak_bonus_per_order,
        greatest_ignore_nulls(delivered._changed_at, shifts._changed_at) as _row_changed_at
    from delivered
    left join shifts
        on
            delivered.courier_id = shifts.courier_id
            and delivered.delivered_at >= shifts.shift_start_at
            and delivered.delivered_at < shifts.shift_end_at
    qualify row_number() over (partition by delivered.order_id order by shifts.shift_start_at) = 1
),

with_shift_totals as (
    select
        *,
        count(shift_id) over (partition by shift_id) as orders_in_shift,
        -- a new order in a shift changes every share in that shift
        max(_row_changed_at) over (partition by coalesce(shift_id, order_id)) as _changed_at
    from matched
)

select
    order_id,
    courier_id,
    shift_id,
    shift_id is not null as has_shift,
    {{ is_peak('delivered_at') }} as is_peak_delivery,
    orders_in_shift,
    coalesce(
        round(datediff('second', shift_start_at, shift_end_at) / 3600 * base_hourly_rate / nullif(orders_in_shift, 0), 2),
        0
    ) as base_pay_share,
    iff(shift_id is not null and {{ is_peak('delivered_at') }}, peak_bonus_per_order, 0) as peak_bonus,
    base_pay_share + peak_bonus as courier_cost,
    _changed_at
from with_shift_totals
