{{ config(
    materialized='incremental',
    unique_key='shift_id',
    incremental_strategy='merge',
    on_schema_change='append_new_columns'
) }}

-- One row per courier shift with what it paid: base hours plus peak bonuses.
with shifts as (
    select * from {{ ref('int_courier_shifts__current') }}
),

orders_in_shift as (
    select
        shift_id,
        count(*) as orders_delivered,
        count_if(is_peak_delivery) as peak_orders,
        sum(peak_bonus) as bonus_pay,
        sum(courier_cost) as pay_charged_to_orders,
        max(_changed_at) as _changed_at
    from {{ ref('int_orders__courier_cost') }}
    where shift_id is not null
    group by shift_id
),

joined as (
    select
        shifts.*,
        coalesce(orders_in_shift.orders_delivered, 0) as orders_delivered,
        coalesce(orders_in_shift.peak_orders, 0) as peak_orders,
        coalesce(orders_in_shift.bonus_pay, 0) as bonus_pay,
        coalesce(orders_in_shift.pay_charged_to_orders, 0) as pay_charged_to_orders,
        greatest_ignore_nulls(shifts._changed_at, orders_in_shift._changed_at) as shift_changed_at
    from shifts
    left join orders_in_shift
        on shifts.shift_id = orders_in_shift.shift_id
),

final as (
    select
        shift_id,
        {{ date_key('shift_start_at') }} as date_key,
        {{ dim_key('city') }} as city_key,
        {{ dim_key('courier_id') }} as courier_key,
        vehicle_type,
        shift_start_at,
        shift_end_at,
        round(datediff('second', shift_start_at, shift_end_at) / 3600, 2) as shift_hours,
        base_hourly_rate,
        peak_bonus_per_order,
        orders_delivered,
        peak_orders,
        round(datediff('second', shift_start_at, shift_end_at) / 3600 * base_hourly_rate, 2) as base_pay,
        bonus_pay,
        base_pay + bonus_pay as total_pay,
        -- what the orders inside the shift were charged; the rest is idle or waiting time
        pay_charged_to_orders,
        total_pay - pay_charged_to_orders as pay_not_charged_to_orders,
        shift_changed_at as _changed_at
    from joined
    where shift_changed_at > {{ last_changed_at() }}
)

{{ contract_columns('final') }}
