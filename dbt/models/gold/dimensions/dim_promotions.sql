-- Promo codes from the campaigns sheet, current state (SCD1).
-- Orders and app events join on the lower-cased code; no code means the "no promo" row.
with final as (
    select
        {{ dbt_utils.generate_surrogate_key(['promo_code']) }} as promo_key,
        campaign_promo_id,
        campaign_name,
        promo_code,
        discount_type,
        discount_value,
        min_order_subtotal,
        start_date,
        end_date,
        target_city,
        target_city is null as is_all_cities
    from {{ ref('int_promotions__current') }}

    union all

    select
        {{ unknown_key() }} as promo_key,
        null as campaign_promo_id,
        'No promo' as campaign_name,
        'no promo' as promo_code,
        null as discount_type,
        null as discount_value,
        null as min_order_subtotal,
        null as start_date,
        null as end_date,
        null as target_city,
        null as is_all_cities
)

{{ contract_columns('final') }}
