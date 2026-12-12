{{ config(
    materialized='incremental',
    unique_key='event_id',
    incremental_strategy='merge',
    on_schema_change='append_new_columns'
) }}

-- One row per app event, with its step in the order funnel.
-- Filtered on when the event reached bronze, not on event time: S3 files have landed
-- up to 55 days after the day they describe, and they must still be picked up.
with events as (
    select * from {{ ref('int_app_events__deduped') }}
    where _changed_at > {{ last_changed_at() }}
),

restaurants as (
    select * from {{ ref('int_restaurants__versions') }}
),

final as (
    select
        events.event_id,
        events.session_id,
        {{ date_key('events.event_at') }} as date_key,
        {{ dim_key('events.city') }} as city_key,
        {{ dim_key('events.user_id') }} as user_key,
        coalesce(restaurants.restaurant_key, {{ unknown_key() }}) as restaurant_key,
        {{ dim_key('events.promo_code') }} as promo_key,
        events.order_id,
        events.event_name,
        case events.event_name
            when 'app_opened' then 1
            when 'restaurant_viewed' then 2
            when 'item_added' then 3
            when 'checkout_started' then 4
            when 'order_placed' then 5
        end as funnel_step,
        events.device_platform,
        events.app_version,
        events.event_at,
        events.ingested_at,
        datediff('second', events.event_at, events.ingested_at) as ingest_lag_seconds,
        {{ business_hour('events.event_at') }} as event_hour_lisbon,
        events.cart_value,
        events.item_count,
        events._changed_at
    from events
    left join restaurants
        on
            events.restaurant_id = restaurants.restaurant_id
            and events.event_at >= restaurants.valid_from
            and events.event_at < restaurants.valid_to
)

{{ contract_columns('final') }}
