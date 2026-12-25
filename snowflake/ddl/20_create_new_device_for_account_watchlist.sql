-- MARTS.VW_NEW_DEVICE_FOR_ACCOUNT_WATCHLIST: fraud-ops-queryable counterpart to the
-- Databricks `add_new_device_for_account_feature` model feature -- flags an account that
-- has started transacting from several brand-new devices in a short window, the clearest
-- single-account-side account-takeover signal in this schema.
--
-- Every watchlist added so far that looks at devices (VW_DEVICE_REUSE_WATCHLIST) looks at
-- it from the *device's* perspective: how many distinct accounts have used one device,
-- which catches a fraud ring working several stolen accounts from one phone/browser. This
-- view is the mirror image, from the *account's* perspective: one account suddenly
-- authenticating from devices it has never used before -- exactly the moment a stolen
-- credential set gets typed into the fraudster's own phone or browser for the first time,
-- with no second account involved at all, so VW_DEVICE_REUSE_WATCHLIST would never catch
-- it. A single new device on its own is routine (a genuine customer's new phone or a
-- reinstalled app) and not itself a signal; this view only flags once an account racks up
-- several *different* brand-new devices inside one trailing window, which a legitimate
-- device upgrade essentially never does.
--
-- `add_new_device_for_account_feature` computes a per-transaction `is_new_device_for_account`
-- flag (this account's first-ever transaction from this device) directly on the Gold
-- feature set for scoring; this view recomputes the same "first time this account used
-- this device" logic independently off RAW.RAW_TRANSACTIONS (the only place `device_id`
-- survives into Snowflake, same as VW_DEVICE_REUSE_WATCHLIST and VW_IP_REUSE_WATCHLIST)
-- and rolls it up per account so fraud-ops can triage "which accounts are burning through
-- new devices right now" without a Databricks notebook. 48h (double VW_DEVICE_REUSE_
-- WATCHLIST's/VW_IP_REUSE_WATCHLIST's 24h) is used rather than reusing their exact window,
-- since a device-adoption burst is inherently a multi-day pattern, not a same-hour one --
-- a 24h window would miss a fraudster who paces the handful of first-use transactions a
-- few hours apart to look less like a burst.

USE SCHEMA FRAUD_PLATFORM.MARTS;

CREATE OR REPLACE VIEW VW_NEW_DEVICE_FOR_ACCOUNT_WATCHLIST AS
WITH device_first_use AS (
  SELECT
    account_id,
    device_id,
    MIN(transaction_ts) AS first_seen_ts
  FROM FRAUD_PLATFORM.RAW.RAW_TRANSACTIONS
  WHERE device_id IS NOT NULL
  GROUP BY account_id, device_id
),
recent_new_devices AS (
  SELECT account_id, device_id, first_seen_ts
  FROM device_first_use
  WHERE first_seen_ts >= DATEADD(hour, -48, CURRENT_TIMESTAMP())
),
account_rollup AS (
  SELECT
    account_id,
    COUNT(DISTINCT device_id) AS new_devices_48h,
    MAX(first_seen_ts)        AS last_new_device_ts
  FROM recent_new_devices
  GROUP BY account_id
)
SELECT
  account_id,
  new_devices_48h,
  last_new_device_ts,
  CASE
    WHEN new_devices_48h >= 3 THEN 'HIGH'
    WHEN new_devices_48h >= 2 THEN 'ELEVATED'
    ELSE 'NORMAL'
  END                       AS new_device_risk_tier
FROM account_rollup
WHERE new_devices_48h >= 2;

-- Fraud-ops triage queue: the individual first-use transactions behind a flagged account,
-- so an analyst goes straight from "this account is burning through new devices" to
-- "these are the actual devices and first-use timestamps to pull up" without a second
-- manual join -- ELEVATED/HIGH accounts only, most new devices first then most recent
-- first-use timestamp first.
--
-- HIGH at 3 rather than VW_DEVICE_REUSE_WATCHLIST's 4-distinct-accounts threshold: this
-- view's unit of measure is devices-per-account over 48h, not accounts-per-device over
-- 24h, so the two thresholds are not directly comparable, but 3 brand-new devices for one
-- account inside two days is already a much rarer legitimate event than 3-4 accounts
-- sharing one device (a household, a shared work terminal) -- so it warrants the same top
-- tier at a lower raw count.
CREATE OR REPLACE VIEW VW_NEW_DEVICE_FOR_ACCOUNT_TRIAGE_QUEUE AS
SELECT
  w.account_id,
  w.new_devices_48h,
  w.new_device_risk_tier,
  w.last_new_device_ts,
  d.device_id,
  d.first_seen_ts
FROM VW_NEW_DEVICE_FOR_ACCOUNT_WATCHLIST w
JOIN (
  SELECT
    account_id,
    device_id,
    MIN(transaction_ts) AS first_seen_ts
  FROM FRAUD_PLATFORM.RAW.RAW_TRANSACTIONS
  WHERE device_id IS NOT NULL
  GROUP BY account_id, device_id
) d
  ON d.account_id = w.account_id
  AND d.first_seen_ts >= DATEADD(hour, -48, CURRENT_TIMESTAMP())
WHERE w.new_device_risk_tier IN ('ELEVATED', 'HIGH')
ORDER BY w.new_devices_48h DESC, d.first_seen_ts DESC;
