-- MARTS.VW_FIRST_TIME_MERCHANT_WATCHLIST: fraud-ops-queryable counterpart to the
-- Databricks `add_first_time_merchant_feature` model feature -- flags an account that has
-- started transacting with several brand-new merchants in a short trailing window.
--
-- `add_first_time_merchant_feature`'s own docstring calls a single first-time-merchant
-- transaction a weak signal on its own (every legitimate account-merchant relationship
-- starts somewhere) and pairs it with `add_amount_deviation_feature` at the model level.
-- This view is the fraud-ops-side analogue of that same insight: one unfamiliar merchant
-- is routine, but an account suddenly transacting with several merchants it has *never*
-- used before, all inside one trailing day, is the shape a stolen card's first wave of
-- real-world testing takes -- a fraudster working down a list of merchants trying the
-- stolen credentials, not one normal new purchase. The structure mirrors
-- `20_create_new_device_for_account_watchlist.sql` (first-use timestamp per grouping key,
-- rolled up per account, filtered to a trailing window), but the grouping key here is
-- `merchant_id` off `MARTS.FCT_TRANSACTIONS` rather than `device_id` off
-- `RAW.RAW_TRANSACTIONS` -- `merchant_id` does survive into the curated fact table, so this
-- view (unlike the device/IP-reuse and new-device-for-account views) can source from the
-- cleaned, deduplicated `FCT_TRANSACTIONS` directly instead of raw.
--
-- 24h rather than VW_NEW_DEVICE_FOR_ACCOUNT_WATCHLIST's 48h: a device-adoption burst is a
-- multi-day pattern (a fraudster paces first-use transactions to look less bursty), but a
-- card-testing sweep across several unfamiliar merchants is typically a same-day event --
-- the fraudster moves fast before the card gets frozen, so a wider window would just dilute
-- the signal with unrelated genuine new-merchant activity picked up over several days.

USE SCHEMA FRAUD_PLATFORM.MARTS;

CREATE OR REPLACE VIEW VW_FIRST_TIME_MERCHANT_WATCHLIST AS
WITH merchant_first_use AS (
  SELECT
    account_id,
    merchant_id,
    MIN(transaction_ts) AS first_seen_ts
  FROM FCT_TRANSACTIONS
  GROUP BY account_id, merchant_id
),
recent_new_merchants AS (
  SELECT
    mfu.account_id,
    mfu.merchant_id,
    mfu.first_seen_ts,
    f.amount
  FROM merchant_first_use mfu
  JOIN FCT_TRANSACTIONS f
    ON f.account_id = mfu.account_id
   AND f.merchant_id = mfu.merchant_id
   AND f.transaction_ts = mfu.first_seen_ts
  WHERE mfu.first_seen_ts >= DATEADD(hour, -24, CURRENT_TIMESTAMP())
),
account_rollup AS (
  SELECT
    account_id,
    COUNT(DISTINCT merchant_id) AS new_merchants_24h,
    SUM(amount)                 AS new_merchant_volume_24h,
    MAX(first_seen_ts)          AS last_new_merchant_ts
  FROM recent_new_merchants
  GROUP BY account_id
)
SELECT
  account_id,
  new_merchants_24h,
  new_merchant_volume_24h,
  last_new_merchant_ts,
  CASE
    WHEN new_merchants_24h >= 4 THEN 'HIGH'
    WHEN new_merchants_24h >= 3 THEN 'ELEVATED'
    ELSE 'NORMAL'
  END                          AS first_time_merchant_tier
FROM account_rollup
WHERE new_merchants_24h >= 3;

-- Fraud-ops triage queue: the individual first-use transactions behind a flagged account,
-- so an analyst goes straight from "this account is sweeping through new merchants" to
-- "these are the actual merchants, amounts, and first-use timestamps to pull up" --
-- ELEVATED/HIGH accounts only, most new merchants first then largest new-merchant volume
-- first, the same combined-signal ordering VW_CURRENCY_DIVERSITY_TRIAGE_QUEUE uses (a wide
-- spread paired with a large trailing volume is the stronger signal of a card being tested
-- across several storefronts rather than one legitimate new habit).
CREATE OR REPLACE VIEW VW_FIRST_TIME_MERCHANT_TRIAGE_QUEUE AS
SELECT
  w.account_id,
  w.new_merchants_24h,
  w.first_time_merchant_tier,
  w.new_merchant_volume_24h,
  w.last_new_merchant_ts,
  r.merchant_id,
  r.first_seen_ts,
  r.amount
FROM VW_FIRST_TIME_MERCHANT_WATCHLIST w
JOIN (
  SELECT
    mfu.account_id,
    mfu.merchant_id,
    mfu.first_seen_ts,
    f.amount
  FROM (
    SELECT account_id, merchant_id, MIN(transaction_ts) AS first_seen_ts
    FROM FCT_TRANSACTIONS
    GROUP BY account_id, merchant_id
  ) mfu
  JOIN FCT_TRANSACTIONS f
    ON f.account_id = mfu.account_id
   AND f.merchant_id = mfu.merchant_id
   AND f.transaction_ts = mfu.first_seen_ts
  WHERE mfu.first_seen_ts >= DATEADD(hour, -24, CURRENT_TIMESTAMP())
) r
  ON r.account_id = w.account_id
WHERE w.first_time_merchant_tier IN ('ELEVATED', 'HIGH')
ORDER BY w.new_merchants_24h DESC, w.new_merchant_volume_24h DESC;
