-- MARTS.VW_IP_REUSE_WATCHLIST: fraud-ops-queryable counterpart to the Databricks
-- `add_ip_reuse_feature` model feature -- flags IP addresses shared by several distinct
-- accounts in a trailing 24h window, the same "ring working several stolen accounts from
-- one NAT'd IP or VPN exit node" signal, surfaced as a lookup table rather than a per-row
-- model feature.
--
-- `add_ip_reuse_feature` computes `distinct_accounts_per_ip_24h` directly on the Gold
-- feature set for scoring; this view recomputes the same rollup independently off
-- RAW.RAW_TRANSACTIONS (the only place `ip_address` survives into Snowflake -- MARTS.
-- FCT_TRANSACTIONS does not carry raw device/network attributes) so fraud-ops can triage
-- "which IPs, and which accounts on them" without a Databricks notebook, the same split
-- this schema already uses for the round-amount-structuring and card-testing watchlists.
--
-- 24h matches `add_ip_reuse_feature`'s window exactly so the two surfaces (model feature,
-- fraud-ops watchlist) never disagree on what counts as "recent".

USE SCHEMA FRAUD_PLATFORM.MARTS;

CREATE OR REPLACE VIEW VW_IP_REUSE_WATCHLIST AS
WITH ip_rollup AS (
  SELECT
    ip_address,
    COUNT(DISTINCT account_id) AS distinct_accounts_24h,
    COUNT(*)                   AS txn_count_24h,
    MAX(transaction_ts)        AS last_transaction_ts
  FROM FRAUD_PLATFORM.RAW.RAW_TRANSACTIONS
  WHERE transaction_ts >= DATEADD(hour, -24, CURRENT_TIMESTAMP())
    AND ip_address IS NOT NULL
  GROUP BY ip_address
)
SELECT
  ip_address,
  distinct_accounts_24h,
  txn_count_24h,
  last_transaction_ts,
  CASE
    WHEN distinct_accounts_24h >= 5 THEN 'HIGH'
    WHEN distinct_accounts_24h >= 3 THEN 'ELEVATED'
    ELSE 'NORMAL'
  END                         AS ip_reuse_risk_tier
FROM ip_rollup
WHERE distinct_accounts_24h >= 2;

-- Fraud-ops triage queue: which accounts actually shared a flagged IP, so an analyst can
-- jump straight from "this IP is hot" to "these are the accounts to pull up" without a
-- second manual join -- ELEVATED/HIGH IPs only, busiest IP first.
CREATE OR REPLACE VIEW VW_IP_REUSE_TRIAGE_QUEUE AS
SELECT
  w.ip_address,
  w.distinct_accounts_24h,
  w.txn_count_24h,
  w.ip_reuse_risk_tier,
  w.last_transaction_ts,
  r.account_id,
  r.transaction_id,
  r.transaction_ts
FROM VW_IP_REUSE_WATCHLIST w
JOIN FRAUD_PLATFORM.RAW.RAW_TRANSACTIONS r
  ON r.ip_address = w.ip_address
  AND r.transaction_ts >= DATEADD(hour, -24, CURRENT_TIMESTAMP())
WHERE w.ip_reuse_risk_tier IN ('ELEVATED', 'HIGH')
ORDER BY w.distinct_accounts_24h DESC, r.transaction_ts DESC;
