-- What each delivered order cost in courier pay, charged by the time the courier spent on it.
--
-- Couriers are paid per hour plus a bonus per order delivered in a peak hour. Shifts
-- aren't linked to orders in any source, and most deliveries fall outside every shift
-- window of their courier in the sheet, so splitting a shift's pay over the orders inside
-- it put a whole shift's pay on a handful of orders and 0 on the rest. Instead:
--   time pay     = minutes from pickup to delivery / 60 x the courier's hourly rate
--   peak bonus   = the courier's bonus per order, if delivered in a peak hour (var peak_hours)
--   courier_cost = time pay + peak bonus
-- The rate comes from the best shift I can find for the courier, in this order:
--   shift            the shift whose window covers the delivery time
--   same_day_shift   the courier's first shift on the same Lisbon day
--   courier_average  the courier's average rate over all their shifts
-- Pay for idle time in a shift isn't charged to any order; fct_courier_shifts shows it.
with delivered as (
    select
        order_id,
        courier_id,
        picked_up_at,
        delivered_at,
        _changed_at
    from {{ ref('int_orders__current') }}
    where delivered_at is not null and courier_id is not null
),

shifts as (
    select * from {{ ref('int_courier_shifts__current') }}
),

courier_rates as (
    select
        courier_id,
        avg(base_hourly_rate) as avg_hourly_rate,
        avg(peak_bonus_per_order) as avg_peak_bonus,
        max(_changed_at) as _changed_at
    from shifts
    group by courier_id
),

covering_shift as (
    select
        delivered.order_id,
        shifts.shift_id,
        shifts.base_hourly_rate,
        shifts.peak_bonus_per_order
    from delivered
    inner join shifts
        on
            delivered.courier_id = shifts.courier_id
            and delivered.delivered_at >= shifts.shift_start_at
            and delivered.delivered_at < shifts.shift_end_at
    qualify row_number() over (partition by delivered.order_id order by shifts.shift_start_at) = 1
),

same_day_shift as (
    select
        delivered.order_id,
        shifts.base_hourly_rate,
        shifts.peak_bonus_per_order
    from delivered
    inner join shifts
        on
            delivered.courier_id = shifts.courier_id
            and {{ business_date('delivered.delivered_at') }} = {{ business_date('shifts.shift_start_at') }}
    qualify row_number() over (partition by delivered.order_id order by shifts.shift_start_at) = 1
),

rated as (
    select
        delivered.order_id,
        delivered.courier_id,
        delivered.picked_up_at,
        delivered.delivered_at,
        covering_shift.shift_id,
        case
            when covering_shift.order_id is not null then 'shift'
            when same_day_shift.order_id is not null then 'same_day_shift'
            when courier_rates.courier_id is not null then 'courier_average'
        end as rate_source,
        coalesce(
            covering_shift.base_hourly_rate, same_day_shift.base_hourly_rate, courier_rates.avg_hourly_rate
        ) as hourly_rate,
        coalesce(
            covering_shift.peak_bonus_per_order, same_day_shift.peak_bonus_per_order, courier_rates.avg_peak_bonus
        ) as peak_bonus_per_order,
        -- a new rate in any of the courier's shifts can change this order's cost
        greatest_ignore_nulls(delivered._changed_at, courier_rates._changed_at) as _changed_at
    from delivered
    left join covering_shift
        on delivered.order_id = covering_shift.order_id
    left join same_day_shift
        on delivered.order_id = same_day_shift.order_id
    left join courier_rates
        on delivered.courier_id = courier_rates.courier_id
)

select
    order_id,
    courier_id,
    shift_id,
    shift_id is not null as has_shift,
    rate_source,
    hourly_rate,
    round(datediff('second', picked_up_at, delivered_at) / 60, 2) as minutes_on_order,
    {{ is_peak('delivered_at') }} as is_peak_delivery,
    coalesce(round(datediff('second', picked_up_at, delivered_at) / 3600 * hourly_rate, 2), 0) as time_pay,
    iff({{ is_peak('delivered_at') }}, coalesce(peak_bonus_per_order, 0), 0) as peak_bonus,
    time_pay + peak_bonus as courier_cost,
    _changed_at
from rated
