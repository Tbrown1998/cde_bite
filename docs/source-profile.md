# Source profile

I profiled all 12 source entities on 11 Dec 2026 with DuckDB notebooks, before writing any
extract or dbt code. This page keeps what I found; the notebooks stay in the repo's history.

The short version: the data is small (about 30 MB, one month), static, and clean at the key
level. The grime sits in phone formats, promo code casing, sheet timestamps and refund order IDs,
plus a batch of repeated GPS pings. That shapes four decisions at the end of this page: no Spark,
the fact grains, which dimensions keep history (SCD2), and the incremental strategy.

## At a glance

| Source | Entity | Rows | Size | Key | Change column | Extract as |
|---|---|---:|---:|---|---|---|
| Supabase | users | 2,000 | 0.5 MB | user_id (uuid, unique) | updated_at | incremental on updated_at |
| Supabase | restaurants | 120 | 0.1 MB | restaurant_id (uuid, unique) | updated_at | incremental on updated_at |
| Supabase | orders | 15,500 | 3.6 MB | order_id (uuid, unique) | updated_at | incremental on updated_at |
| Supabase | order_items | 38,754 | 5.5 MB | order_item_id (uuid, unique) | created_at only | incremental on created_at |
| Supabase | payments | 17,327 | 2.9 MB | payment_id (uuid, unique) | updated_at | incremental on updated_at |
| Supabase | couriers | 150 | 0.1 MB | courier_id (uuid, unique) | none | full refresh, append |
| S3 | app_events | 77,490 | 6.4 MB in 31 files | event_id (unique) | file arrival | new files only |
| S3 | driver_gps_pings | 80,073 | 7.1 MB in 31 files | ping_id (832 repeats) | file arrival | new files only |
| Sheets | courier_shifts_incentives | 3,472 | small | shift_id (unique) | none | full refresh, append |
| Sheets | marketing_campaigns_promos | 5 | small | campaign_promo_id (unique) | none | full refresh, append |
| Sheets | restuarant_commission_contracts | 240 | small | contract_id (unique) | effective_from / effective_to | full refresh, append |
| Sheets | support_refunds_disputes | 662 | small | ticket_id (unique) | none | full refresh, append |

## Supabase

The 6 tables live in the schema `cde_capstone_project`, not `public`. The database defines no
primary or foreign key constraints, so my dbt tests are the only thing guarding keys.

What's clean:

- Every primary key is unique and never null, and every foreign key resolves (0 orphans).
  `orders.courier_id` is null on 437 orders, which are exactly the orders still in `placed`.
- Every timestamp is a real `timestamptz` in UTC. No text dates, nothing unparseable.
- Money adds up on every row: subtotal + delivery fee - discount = total, quantity x unit price =
  line total, and order items sum to the subtotal. Currency is always EUR.
- Status columns have one spelling each: 5 order statuses, 2 payment statuses, 4 payment methods,
  3 account statuses (active 1,887, suspended 83, deleted 30).
- The order lifecycle is consistent: no step out of order, no order both delivered and cancelled,
  and each status has exactly the timestamps it should. 2,000 orders are still open
  (437 placed, 744 preparing, 819 picked up).

Cursor fitness:

| Table | Null updated_at | Before created | Rows changed after creation | Last update |
|---|---:|---:|---:|---|
| users | 0 | 0 | 1,940 of 2,000 | 2026-10-28 |
| restaurants | 0 | 0 | 112 of 120 | 2026-11-11 |
| orders | 0 | 0 | 15,063 of 15,500 | 2026-11-01 |
| payments | 0 | 0 | 3,654 of 17,327 | 2026-10-31 |

`updated_at` is a usable cursor on all four. Most rows change after they're created, so these
tables need `merge` downstream, not plain append. `order_items` has only `created_at` and its
rows never change. `couriers` has no change column at all, so it's a full refresh.

Grime to clean in silver:

- `users.phone_number` comes in at least 8 shapes, for example `9999999999`,
  `(999)999-9999`, `999.999.9999` and versions with an extension (`...a99999`). I normalise
  to digits and split off the extension.
- `orders.promo_code` has 10 raw spellings of 5 codes (2,794 rows with upper case). I lower-case it
  before joining to the campaigns sheet.
- Emails are clean: 0 bad shapes, 0 duplicates after trimming and lower-casing, 3 domains.
- Payments: 13,673 orders have one attempt and 1,827 have two. 959 orders have a single
  failed attempt, 139 failed both, and no order has two successes. `provider_txn_ref` is never
  duplicated.

Volume: orders run from 1 to 31 Oct 2026 at 500 a day, items at about 1,250 a day, payments at
about 560 a day. Users signed up between April and September 2026.

Delivery time from placed to delivered: p50 48 min, p90 64 min, p99 75 min, max 88 min.

## S3 events and GPS pings

Layout: `cdebite/<stream>/year=YYYY/month=MM/day=DD/part-000.snappy.parquet`, one file per day,
about 0.2 MB each. `year`, `month` and `day` exist only in the folder names, not inside the files,
and `day` keeps its leading zero (`01`). All 31 files of each stream share one schema.

All 62 files were written on 25 Nov 2026 within a few minutes, up to 55 days after their
partition date. Inside the files, rows are on time: ingestion lag is at most 1 minute, and no row
sits in the wrong day folder. So late data here arrives as whole files, not as late rows.

`app_events`:

- 77,490 events, 2,500 a day, event_id unique, no repeats.
- 5 event names, one spelling each, about 15,500 each: app_opened, restaurant_viewed,
  item_added, checkout_started, order_placed. `order_placed` carries the order_id on all 15,500,
  matching Supabase exactly.
- `event_properties` is a JSON string with two keys on every row: `cart_value` and `item_count`.
- `user_id`, `order_id` and `restaurant_id` are strings holding uuids. All of them resolve in
  Supabase.
- 3 platforms (android, web, ios), 3 app versions, the same 4 cities.

`driver_gps_pings`:

- 80,073 pings, about 2,580 a day, for about 12,900 orders (6 pings per order at the median, 8 at most).
- 832 `ping_id`s appear twice in the same file. The copies are identical except
  `received_at`, so they're retries. In silver I keep the earliest `received_at`.
- Positions all fall inside Portugal, speed 12 to 38 km/h, heading 0 to 360, battery 15 to 100 %,
  accuracy p95 19 m. Courier status is `delivering` or `delivered`.
- Every courier_id and order_id resolves in Supabase.

## Google Sheets

Headers are already clean snake_case in all 4 sheets. No blank rows and no duplicate rows.

`courier_shifts_incentives` (3,472 shifts, 150 couriers): `shift_start_ts` and `shift_end_ts`
have unpadded hours in about 16 % of rows (`2026-10-03 7:00:00`) and no time zone.
`base_hourly_rate` is 12, 14 or 16 and `peak_bonus_per_order` is 1.5, 2 or 3. Every courier
resolves. Each row is one shift, so this is a fact, not a dimension.

`marketing_campaigns_promos` (5 campaigns): one row per promo code, all 5 codes used in orders.
Codes are mixed case (`aaa99` and `AAA99` shapes). `discount_type` is percentage (15) or
fixed_amount (5), minimum subtotal 12, all running 26 Sep to 16 Nov 2026. `target_city` uses
`ALL` as a wildcard on 2 rows.

`restuarant_commission_contracts` (240 contracts, 120 restaurants): the sheet name keeps the
source's spelling. Every restaurant has exactly 2 contracts, 1 Sep to 16 Oct 2026 and
17 Oct 2026 to 31 Dec 2099 (open-ended), with no gaps and no overlaps. `commission_pct` and
`onboarding_fee` change between versions. `commission_pct` is a percentage number (20 means 20 %,
some 17.5). The rate change on 17 Oct falls mid-month, so order margin must use the contract that
was valid when the order was placed.

`support_refunds_disputes` (662 tickets): one ticket per order. 220 `order_id`s are upper case or
start with `#`. After trimming, removing the `#` and lower-casing, all 662 resolve. `created_at`
has no seconds and unpadded hours (`2026-10-05 9:41`). 4 reasons, 2 statuses (approved 336,
pending 326).

The sheet timestamps have no time zone. I treat them as Lisbon local time (Europe/Lisbon), since
operations staff type them, and convert to UTC in silver.

## Is the source still changing?

No. All 12 sources are static: orders stop on 1 Nov, the S3 files were written once on 25 Nov,
restaurants last changed on 11 Nov, and the brief calls the sheets static. The pipeline still runs
incrementally, so a rerun loads nothing new and it behaves correctly if the sources ever start
moving.

## Decisions

### No Spark

The largest entity is 7 MB and the busiest day holds under 3,000 rows per stream. dlt with
pyarrow on the Airflow host and an X-Small Snowflake warehouse handle that in seconds. Spark
starts to pay off somewhere above tens of GB or when a single day stops fitting in one machine's
memory. Here it would only add a cluster to pay for and run.

### Fact grains and SCD2

| Gold table | Grain | Rows today | Built from |
|---|---|---:|---|
| fct_orders | one row per order, accumulating (status timestamps fill in) | 15,500 | orders, items, payments, refunds, contract valid at placed_at |
| fct_order_items | one row per order item | 38,754 | order_items |
| fct_payments | one row per payment attempt | 17,327 | payments |
| fct_app_events | one row per app event | 77,490 | app_events |
| fct_deliveries | one row per order with GPS (pings, duration, distance) | about 12,900 | driver_gps_pings after dedup |
| fct_courier_shifts | one row per shift | 3,472 | courier_shifts_incentives |
| fct_refunds | one row per support ticket | 662 | support_refunds_disputes |

Raw pings stay queryable in silver. Gold keeps one delivery row per order, because analysts ask
about deliveries, not about pings.

History (SCD2):

- Restaurant commission contracts: SCD2 straight from the sheet, using `effective_from` and
  `effective_to` as the validity window. No snapshot is needed, because the source already holds
  the history.
- Restaurants: SCD2 built over bronze. Every extract lands as new rows, so a change to
  `is_active`, `cuisine_type` or `avg_prep_time_mins` becomes a new version.
- Users, couriers and promos: current state only (SCD1). Nothing in the questions the brief asks
  depends on a user's or courier's past city.

### Incremental strategy

This was my plan at the time. I built it, and later replaced it with a full rebuild of every table,
which takes a few minutes at this size ([data-model.md](data-model.md#how-the-tables-are-built)).

The rule I wrote before profiling said microbatch for late-arriving events. The data changed
that: lateness here comes as whole files landing weeks after their day (55 days in this batch),
not as rows a few minutes late. A microbatch model filtered on event time would need a lookback
of months to catch such a file.

- Facts from Supabase (orders, payments): `merge` on the key, picking up rows whose `_loaded_at`
  is newer than the latest in the target. That handles updates and reruns.
- Event facts (app_events, deliveries): `merge` on event_id or order_id, filtered on bronze
  `_loaded_at`, not on event time. A file that lands late is still new to bronze, so it gets picked
  up, and the merge keeps reruns from making duplicates.
- Insert-only facts (order_items, shifts, refunds): `merge` on the key as well. It costs nothing
  at this size and keeps every run idempotent.
- Dimensions: rebuilt as tables each run (they're under 3,000 rows).
- microbatch, delete+insert and insert_overwrite stay unused. Snowflake's insert_overwrite
  replaces the whole table, and delete+insert brings no benefit over merge at this size.

## What this changes downstream

- Extraction: the S3 streams are read by new file (dlt filesystem with an incremental on the
  file's modification time), not by partition date. Supabase reads come from the
  `cde_capstone_project` schema.
- Silver dedup rules: GPS pings by `ping_id`, keeping the earliest `received_at`. Refund
  `order_id` gets trimmed, `#` removed, lower-cased.
- Silver parsing: sheet timestamps with unpadded hours, refund times without seconds, Lisbon to
  UTC, `commission_pct` divided by 100, `target_city = 'ALL'` as a wildcard, phone numbers to
  digits.
- dbt tests: unique and not-null on every key, relationships on every foreign key,
  accepted_values on the status, method, platform, city and event name columns, and
  `subtotal + fee - discount = total` as an expression test.
