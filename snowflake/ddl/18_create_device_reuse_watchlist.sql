-- MARTS.VW_DEVICE_REUSE_WATCHLIST: fraud-ops-queryable counterpart to the Databricks
-- `add_device_reuse_feature` model feature -- flags devices shared by several distinct
-- accounts in a trailing 24h window, the same "ring working several stolen accounts from
-- one device" signal, surfaced as a lookup table rather than a per-row model feature.
--
-- `add_device_reuse_feature` computes `distinct_accounts_per_device_24h` directly on the
-- Gold feature set for scoring; this view recomputes the same rollup independently off
-- RAW.RAW_TRANSACTIONS (the only place `device_id` survives into Snowflake -- MARTS.
-- FCT_TRANSACTIONS does not carry raw device/network attributes, same as `ip_address`) so
-- fraud-ops can triage "which devices, and which accounts on them" without a Databricks
-- notebook, the same split this schema already uses for the IP-reuse and round-amount-
-- structuring watchlists. Unlike IP-reuse, `device_id` is only populated for channels that
-- actually fingerprint a device (the mobile app, a recognized browser), so this view is a
-- narrower, higher-confidence companion to `VW_IP_REUSE_WATCHLIST` rather than a
-- replacement for it -- a device match is a much stronger signal than an IP match, since a
-- shared IP can also come from a NAT gateway or a coffee-shop Wi-Fi with no fraud involved.
--
-- 24h matches `add_device_reuse_feature`'s window exactly so the two surfaces (model
-- feature, fraud-ops watchlist) never disagree on what counts as "recent".

USE SCHEMA FRAUD_PLATFORM.MARTS;

CREATE OR REPLACE VIEW VW_DEVICE_REUSE_WATCHLIST AS
WITH device_rollup AS (
  SELECT
    device_id,
    COUNT(DISTINCT account_id) AS distinct_accounts_24h,
    COUNT(*)                   AS txn_count_24h,
    MAX(transaction_ts)        AS last_transaction_ts
  FROM FRAUD_PLATFORM.RAW.RAW_TRANSACTIONS
  WHERE transaction_ts >= DATEADD(hour, -24, CURRENT_TIMESTAMP())
    AND device_id IS NOT NULL
  GROUP BY device_id
)
SELECT
  device_id,
  distinct_accounts_24h,
  txn_count_24h,
  last_transaction_ts,
  CASE
    WHEN distinct_accounts_24h >= 4 THEN 'HIGH'
    WHEN distinct_accounts_24h >= 2 THEN 'ELEVATED'
    ELSE 'NORMAL'
  END                         AS device_reuse_risk_tier
FROM device_rollup
WHERE distinct_accounts_24h >= 2;

-- Fraud-ops triage queue: which accounts actually shared a flagged device, so an analyst
-- can jump straight from "this device is hot" to "these are the accounts to pull up"
-- without a second manual join -- ELEVATED/HIGH devices only, busiest device first.
--
-- Risk tiers are set one notch lower than VW_IP_REUSE_WATCHLIST's (ELEVATED at 2 distinct
-- accounts rather than 3, HIGH at 4 rather than 5): a device fingerprint is a much harder
-- thing for two unrelated cardholders to share legitimately than an IP address, so fewer
-- accounts on the same device already warrants the same level of attention.
CREATE OR REPLACE VIEW VW_DEVICE_REUSE_TRIAGE_QUEUE AS
SELECT
  w.device_id,
  w.distinct_accounts_24h,
  w.txn_count_24h,
  w.device_reuse_risk_tier,
  w.last_transaction_ts,
  r.account_id,
  r.transaction_id,
  r.transaction_ts
FROM VW_DEVICE_REUSE_WATCHLIST w
JOIN FRAUD_PLATFORM.RAW.RAW_TRANSACTIONS r
  ON r.device_id = w.device_id
  AND r.transaction_ts >= DATEADD(hour, -24, CURRENT_TIMESTAMP())
WHERE w.device_reuse_risk_tier IN ('ELEVATED', 'HIGH')
ORDER BY w.distinct_accounts_24h DESC, r.transaction_ts DESC;
