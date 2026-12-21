# Data model

Gold is a star schema: 7 fact tables that share 7 conformed dimensions, built by dbt on
Snowflake. Silver cleans each bronze table, then picks the current version of each row,
removes repeats and builds history. The dbt code is in [dbt/](../dbt/README.md); the
data facts behind every rule are in [source-profile.md](source-profile.md).

## Layers

| Layer | Where (prod) | Prefix | Materialized | Job |
|---|---|---|---|---|
| Bronze | `CDEBITE_RAW.BRONZE` | none | tables, append-only | every landing file as loaded, plus `_LANDING_FILE`, `_LANDING_FILE_ROW`, `_LOADED_AT` |
| Silver staging | `CDEBITE_PROD.SILVER` | `stg_<source>__<table>` | tables | rename, cast, clean; every version kept |
| Silver intermediate | `CDEBITE_PROD.SILVER` | `int_<entity>__<verb>` | tables | current version, dedup, SCD2, courier pay |
| Gold dimensions | `CDEBITE_PROD.GOLD` | `dim_` | tables | conformed entities with surrogate keys |
| Gold facts | `CDEBITE_PROD.GOLD` | `fct_` | incremental merge | one declared grain each |

Silver is always tables: the cleaned data is stored once, so gold and anyone reading
silver get exactly the same rows, and building gold never repeats the cleaning. If gold
ever needs a view (a thin reporting layer over a fact), that's the only place views go.

## Bus matrix

| Fact (grain) | Date | City | User | Restaurant | Contract | Courier | Promotion |
|---|---|---|---|---|---|---|---|
| `fct_orders` (one row per order) | x | x | x | x | x | x | x |
| `fct_order_items` (one row per item line) | x | x | x | x | | | |
| `fct_payments` (one row per payment attempt) | x | x | x | x | | | |
| `fct_app_events` (one row per app event) | x | x | x | x | | | x |
| `fct_deliveries` (one row per order with GPS) | x | x | x | x | | x | |
| `fct_courier_shifts` (one row per shift) | x | x | | | | x | |
| `fct_refunds` (one row per support ticket) | x | x | x | x | | x | |

Date and City are on every fact, so any two facts can be compared by day and city.

## ERD

```mermaid
erDiagram
    dim_date ||--o{ fct_orders : "placed on"
    dim_city ||--o{ fct_orders : "in"
    dim_users ||--o{ fct_orders : "places"
    dim_restaurants ||--o{ fct_orders : "prepares"
    dim_restaurant_contracts ||--o{ fct_orders : "prices"
    dim_couriers ||--o{ fct_orders : "delivers"
    dim_promotions ||--o{ fct_orders : "discounts"
    fct_orders ||--|{ fct_order_items : "contains"
    fct_orders ||--o{ fct_payments : "paid by"
    fct_orders ||--o| fct_deliveries : "tracked by"
    fct_orders ||--o| fct_refunds : "disputed in"
    dim_users ||--o{ fct_app_events : "does"
    dim_promotions ||--o{ fct_app_events : "seen in"
    dim_couriers ||--o{ fct_courier_shifts : "works"
    dim_couriers ||--o{ fct_deliveries : "drives"
    dim_city ||--o{ fct_courier_shifts : "in"
    dim_date ||--o{ fct_app_events : "on"
    dim_date ||--o{ fct_courier_shifts : "on"
    dim_date ||--o{ fct_refunds : "opened on"

    fct_orders {
        string order_id PK
        number date_key FK
        string city_key FK
        string user_key FK
        string restaurant_key FK
        string contract_key FK
        string courier_key FK
        string promo_key FK
        string order_status
        timestamp placed_at
        timestamp delivered_at
        number subtotal_amount
        number delivery_fee
        number discount_amount
        number commission_amount
        number courier_cost
        number refund_amount
        number net_contribution_margin
    }
    fct_order_items {
        string order_item_id PK
        string order_id FK
        string item_name
        string item_category
        number quantity
        number line_total
    }
    fct_payments {
        string payment_id PK
        string order_id FK
        string payment_method
        string payment_status
        number attempt_number
        number amount
    }
    fct_app_events {
        string event_id PK
        string session_id
        string user_key FK
        string promo_key FK
        string event_name
        number funnel_step
        number cart_value
    }
    fct_deliveries {
        string order_id PK
        string courier_key FK
        number ping_count
        number distance_km
        number transit_minutes
    }
    fct_courier_shifts {
        string shift_id PK
        string courier_key FK
        string city_key FK
        number shift_hours
        number total_pay
    }
    fct_refunds {
        string ticket_id PK
        string order_id FK
        string reason
        string status
        number refund_amount
    }
    dim_restaurants {
        string restaurant_key PK
        string restaurant_id
        string cuisine_type
        number avg_prep_time_mins
        timestamp valid_from
        timestamp valid_to
    }
    dim_restaurant_contracts {
        string contract_key PK
        string restaurant_id
        number commission_rate
        date valid_from
        date valid_to
    }
```

## Cleaning and cross-source mapping

| Problem in the sources | Where I fix it | Result |
|---|---|---|
| IDs typed by hand in sheets (spaces, capitals, `#ABC` on 220 refund order IDs) | staging, `clean_id` on every ID in every source | one shape for every ID: trimmed lower-case text |
| Phone numbers in 8+ formats, some with extensions | `stg_supabase__users`, `stg_supabase__couriers` | digits only, extension in its own column |
| Emails with spaces and capitals | `stg_supabase__users` | trimmed lower case, plus email domain |
| Names with extra spaces and odd casing | users, couriers | single spaces, capitalised words |
| Promo codes in 10 spellings of 5 codes (orders, app events, campaigns sheet) | staging of all three | lower case, so all three sources join on one code |
| Sheet times: Lisbon local, no zone, unpadded hours, no seconds | sheets staging | parsed and converted to UTC (summer time included) |
| Every sheet cell is text (rates, money, dates) | sheets staging | numbers and dates with real types |
| Commission as a percent number (20 = 20 %) | contracts staging | rate (0.20) |
| Target city `ALL` | promos staging | NULL meaning every city |
| City spelled per source | every staging model | capitalised; one `dim_city` row per city |
| A row lands again each time it changes; couriers and sheets land a full copy daily | intermediate `current_version` | one current row per key |
| 832 GPS pings sent twice | `int_gps_pings__deduped` | first one received kept |
| JSON text in app events | `stg_bootcamp_s3__app_events` | `cart_value` and `item_count` columns |

Every column name is snake_case, timestamps end in `_at` (UTC), money ends in `_amount`
or names its use (`delivery_fee`), and true/false columns start with `is_` or `has_`.

How the sources map onto each other, and the test that proves each link:

| From | ID | To (Supabase) | Test |
|---|---|---|---|
| orders | user_id, restaurant_id, courier_id, promo_code | users, restaurants, couriers, campaigns sheet | relationships |
| app events (S3) | user_id, order_id, restaurant_id, promo_code | users, orders, restaurants, campaigns sheet | relationships |
| GPS pings (S3) | courier_id, order_id | couriers, orders | relationships |
| contracts sheet | restaurant_id (and the name on the contract) | restaurants | relationships, plus a warning if the name disagrees |
| shifts sheet | courier_id | couriers | relationships |
| refunds sheet | order_id (after cleaning) | orders | relationships |
| order items, payments | order_id | orders | relationships |

## Facts

| Fact | Type | Merge key | Main measures |
|---|---|---|---|
| `fct_orders` | accumulating snapshot | `order_id` | amounts, status times, minutes to accept / prepare / deliver, prep minutes over the restaurant's promise, payment attempts, commission, courier cost, approved refund, net contribution margin |
| `fct_order_items` | transaction | `order_item_id` | quantity, unit price, line total |
| `fct_payments` | transaction | `payment_id` | amount, attempt number, is_success, is_retry |
| `fct_app_events` | transaction | `event_id` | funnel step 1 to 5, cart value, item count, ingest lag |
| `fct_deliveries` | per order, from GPS pings | `order_id` | pings, retries dropped, distance km, speed, lowest battery |
| `fct_courier_shifts` | transaction | `shift_id` | shift hours, orders delivered, peak orders, base pay, bonus pay |
| `fct_refunds` | transaction | `ticket_id` | refund amount, hours from delivery to ticket |

## Dimensions

| Dimension | History | Built from |
|---|---|---|
| `dim_date` | static | date spine 2026 to 2027; `date_key` is YYYYMMDD of the Lisbon date |
| `dim_city` | SCD1 | every city named in any source |
| `dim_users` | SCD1 | latest version per user; no name, email or phone |
| `dim_restaurants` | SCD2 | every bronze version; a new version only when a tracked column changes |
| `dim_restaurant_contracts` | SCD2 | the contracts sheet's own effective dates; rate = percent / 100 |
| `dim_couriers` | SCD1 | newest full copy; no name or phone |
| `dim_promotions` | SCD1 | newest copy of the campaigns sheet; codes lower case |

Every SCD2 window reads the same way: `valid_from <= time < valid_to`. The first version
of each restaurant starts at 1900-01-01: my first extract ran in December 2026, orders go
back to October, and the one state I know covers all earlier time.

## Order margin

For delivered orders:

```
net_contribution_margin = subtotal x commission rate + delivery fee
                          - discount - courier cost - approved refund
```

Cancelled orders get minus the approved refund; open orders have no margin yet.

- Commission uses the contract valid on the day the order was placed (rates changed on
  17 Oct 2026, mid-month).
- Discounts are paid by CDEBite.
- Courier cost: the minutes from pickup to delivery at the courier's hourly rate, plus
  the peak bonus for orders delivered in a peak hour (12:00 to 14:00 and 19:00 to 21:00
  Lisbon, var `peak_hours`). The rate comes from the shift covering the delivery, else
  the courier's first shift that Lisbon day, else the courier's average rate
  (`courier_rate_source`). I first split each shift's pay evenly over the orders inside
  it, but 81 % of deliveries fall outside every shift window in the sheet, which put a
  whole shift's pay on a few orders and 0 on the rest. Pay for idle time stays on
  `fct_courier_shifts` (`pay_not_charged_to_orders`).
- Not in the margin: the onboarding fee (once per contract, not per order) and card fees
  (no source has them).

## Keys, time zones, personal data

- Surrogate keys are MD5 hashes of the natural key (`dbt_utils.generate_surrogate_key`),
  plus `valid_from` for SCD2 rows. A hash is the same on every run, so an incremental fact
  never points at a key that moved.
- Each dimension has an unknown row with key `-1`. Facts point there instead of NULL
  (orders not yet assigned a courier, orders without a promo code).
- Timestamps are stored in UTC. Date keys and hour-of-day columns use Lisbon time. Sheet
  times are typed in Lisbon time and converted to UTC in staging.
- Names, emails and phone numbers stay in silver. The read-only `REPORTER` role reads gold only.

## Incremental loads

Every intermediate model carries `_changed_at`, the time its current content first
reached bronze. Each fact merges only rows past the newest `_changed_at` it holds.
Couriers and the sheets land a full copy every day, so bronze `_LOADED_AT` would make
every row look new every run; `_changed_at` moves only when a value changes. Files that
land weeks after the day they describe are still picked up, because the filter is load
time, never event time.

`fct_orders` rebuilds every order touched since the last run by its order row, payments,
items, refund, pings, courier shift or restaurant contract.

## Contracts

Gold is what analysts read, so its shape is a promise. Every gold model has an enforced
dbt contract: the YAML lists every column with its data type, and dbt refuses to build a
model whose SQL returns a missing, extra, renamed or retyped column.

- The last select of each gold model is `contract_columns('final')`, a macro that casts
  every column to the type in the YAML. The types live in one place.
- `not_null` constraints on every key and on `_changed_at`. Snowflake enforces them
  while it writes the table, so a NULL key stops the build instead of reaching a report.
- `primary_key` on each table's grain. Snowflake records it (BI tools and catalogs can
  read it) but doesn't enforce it, so the `unique` test stays.
- No `foreign_key` constraints: Snowflake drops a foreign key when the table it points
  to is replaced, and my dimensions are rebuilt every run. `relationships` tests check
  every link instead.
- Descriptions on every gold column reach Snowflake as column comments (`persist_docs`).

## Tests

- `unique` on every key, `not_null` (as a constraint in gold), `relationships` from every
  fact key to its dimension.
- `accepted_values` on statuses, methods, platforms and event names.
- Money adds up (`subtotal + fee - discount = total`, `quantity x unit price = line total`,
  item lines sum to the subtotal), at most one successful payment per order, every order
  finds its contract.
- SCD2 windows never overlap and leave no gaps (`dbt_utils.mutually_exclusive_ranges`).
- Source freshness on the daily full-copy sources.
- Gold reconciles with silver: equal row counts per fact, and the order, payment, item
  and refund euros add up to the same totals.
- Ranges with a reason: rates between 0 and 1, money never negative, funnel steps 1 to
  5. Plausibility ranges I picked myself (delivery under 4 hours, scooter under 120
  km/h) only warn.
- Unit tests for phone cleaning, sheet time parsing, GPS dedup, restaurant history,
  courier pay, and the order margin with the restaurant version an order picks.
- Elementary watches bronze: a column added, removed or retyped by schema evolution
  shows up as a warning, and `fct_orders` gets a volume anomaly check.
- Landing files whose last COPY failed (`AUDIT.FILE_LOADS`) show up as a warning.

Failing rows are stored in a `TEST_FAILURES` schema, one table per test, so I can query
exactly which rows broke. Row rules use `dbt_utils` tests because they store the whole
row; table rules use `dbt_expectations`.

Elementary records every dbt run and test result in the `ELEMENTARY` schema, and
`edr report` turns that history into one HTML page.

## Choices I made

| Choice | Picked | Instead of | Why |
|---|---|---|---|
| Model shape | star schema | one wide table per question; Data Vault | built for BI tools; Data Vault adds hubs and links 12 tables don't need |
| Restaurant history | SCD2 model over bronze | `dbt snapshot` | bronze keeps every extract, so history can be rebuilt any time; a snapshot can't |
| Contract history | the sheet's own dates | snapshot | the sheet already holds the history |
| Courier cost per order | time on the order x hourly rate | shift pay split over the orders in the shift | shifts and deliveries barely line up in the data; time-based cost works for every order |
| Fact loads | merge on `_changed_at` | full rebuild; microbatch | idempotent, and catches files that land 55 days late; microbatch filters on event time and would miss them |
| Time of day | columns on the fact | a time dimension | only hour and a peak flag are needed |
| City | conformed `dim_city` | city text on each table | one spelling for every fact |
| Personal data | kept out of gold | masking policies | schema grants already separate the roles |
| Gold shape | enforced contracts | tests only | a wrong type or a missing column stops the build instead of breaking a report |
| Data observability | Elementary (dbt package + `edr`) | Great Expectations, Soda | runs inside the dbt build I already have, results land in Snowflake |
| dbt version | dbt Core 1.12 | dbt v2 | v2 can't sign in to Snowflake with workload identity yet |
