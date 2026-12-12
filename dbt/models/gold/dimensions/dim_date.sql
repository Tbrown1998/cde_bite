-- One row per calendar day. Facts join on date_key (YYYYMMDD of the Lisbon date).
with days as (
    {{ dbt_utils.date_spine(
        datepart='day',
        start_date="'" ~ var('date_spine_start') ~ "'::date",
        end_date="'" ~ var('date_spine_end') ~ "'::date"
    ) }}
),

final as (
    select
        to_number(to_char(date_day, 'YYYYMMDD')) as date_key,
        date_day::date as date_day,
        year(date_day) as year_number,
        quarter(date_day) as quarter_number,
        month(date_day) as month_number,
        monthname(date_day) as month_name,
        to_char(date_day, 'YYYY-MM') as year_month,
        weekiso(date_day) as iso_week_number,
        dayofweekiso(date_day) as iso_day_of_week,
        dayname(date_day) as day_name,
        dayofweekiso(date_day) in (6, 7) as is_weekend
    from days
)

{{ contract_columns('final') }}
-- drill: a pull request that changes this model (never merged)
