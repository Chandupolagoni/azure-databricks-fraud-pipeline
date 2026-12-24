-- MARTS.VW_MERCHANT_VOLUME_SPIKE_WATCHLIST: flags a merchant transacting far hotter than
-- its own recent baseline, right now.
--
-- VW_MERCHANT_RISK_SUMMARY (06_create_merchant_risk_view.sql) already gives fraud-ops a
-- trailing-30-day flagged-rate view per merchant, but a flagged *rate* can look perfectly
-- normal while the merchant's raw *volume* spikes -- a compromised POS terminal or a
-- complicit merchant suddenly batching through a run of stolen cards often clears the
-- model's per-transaction threshold on only a handful of the batch, leaving the 30-day
-- flagged rate essentially unmoved while the hourly count itself tells a very different
-- story. Every account-side watchlist added so far (account velocity, card-testing,
-- impossible-travel, currency-diversity, round-amount, IP/device-reuse) looks at a single
-- account's behavior; this is the first one driven by the *merchant* side instead, which a
-- card-testing or laundering ring working one compromised merchant across many different
-- stolen accounts can otherwise dodge entirely (no individual account ever looks unusual).
--
-- The baseline is each merchant's own trailing-7-day average hourly volume rather than a
-- fixed count, since a high-volume merchant's normal hour and a low-volume merchant's
-- normal hour are wildly different scales -- comparing both against one flat threshold
-- would either miss the high-volume merchant's real spikes or constantly false-positive on
-- the low-volume one. Merchants with fewer than 1 transaction/hour on average over the
-- trailing week are excluded from a tier verdict (`INSUFFICIENT_BASELINE`) rather than
-- flagged on a ratio computed from noise. The 5x/3x spike-ratio tiers and the 10/5
-- minimum-hourly-count floors are starting points, not tuned thresholds -- a real
-- deployment would calibrate both against this portfolio's actual per-merchant-category
-- volume distribution.

USE SCHEMA FRAUD_PLATFORM.MARTS;

CREATE OR REPLACE VIEW VW_MERCHANT_VOLUME_SPIKE_WATCHLIST AS
WITH trailing_7d AS (
  SELECT
    merchant_id,
    COUNT(*) AS txn_count_7d
  FROM FCT_TRANSACTIONS
  WHERE transaction_ts >= DATEADD(hour, -168, CURRENT_TIMESTAMP())
  GROUP BY merchant_id
),
trailing_1h AS (
  SELECT
    merchant_id,
    COUNT(*)                        AS txn_count_1h,
    COUNT(DISTINCT account_id)      AS distinct_accounts_1h,
    SUM(amount)                     AS txn_volume_1h
  FROM FCT_TRANSACTIONS
  WHERE transaction_ts >= DATEADD(hour, -1, CURRENT_TIMESTAMP())
  GROUP BY merchant_id
)
SELECT
  m.merchant_id,
  m.merchant_category,
  COALESCE(b.txn_count_7d, 0)                                         AS txn_count_7d,
  ROUND(COALESCE(b.txn_count_7d, 0) / 168.0, 4)                       AS avg_hourly_txn_count_7d,
  COALESCE(h.txn_count_1h, 0)                                         AS txn_count_1h,
  COALESCE(h.distinct_accounts_1h, 0)                                 AS distinct_accounts_1h,
  COALESCE(h.txn_volume_1h, 0)                                        AS txn_volume_1h,
  ROUND(
    COALESCE(h.txn_count_1h, 0) / NULLIF(COALESCE(b.txn_count_7d, 0) / 168.0, 0),
    2
  )                                                                    AS hourly_spike_ratio,
  CASE
    WHEN COALESCE(b.txn_count_7d, 0) / 168.0 < 1 THEN 'INSUFFICIENT_BASELINE'
    WHEN COALESCE(h.txn_count_1h, 0) >= 10
      AND COALESCE(h.txn_count_1h, 0) / NULLIF(COALESCE(b.txn_count_7d, 0) / 168.0, 0) >= 5
      THEN 'HIGH'
    WHEN COALESCE(h.txn_count_1h, 0) >= 5
      AND COALESCE(h.txn_count_1h, 0) / NULLIF(COALESCE(b.txn_count_7d, 0) / 168.0, 0) >= 3
      THEN 'ELEVATED'
    ELSE 'NORMAL'
  END                                                                  AS spike_tier
FROM DIM_MERCHANT m
LEFT JOIN trailing_7d b ON m.merchant_id = b.merchant_id
LEFT JOIN trailing_1h h ON m.merchant_id = h.merchant_id
WHERE COALESCE(h.txn_count_1h, 0) > 0;

-- Fraud-ops triage queue: merchants flagged HIGH or ELEVATED, worst first by spike ratio.
CREATE OR REPLACE VIEW VW_MERCHANT_VOLUME_SPIKE_TRIAGE_QUEUE AS
SELECT *
FROM VW_MERCHANT_VOLUME_SPIKE_WATCHLIST
WHERE spike_tier IN ('HIGH', 'ELEVATED')
ORDER BY hourly_spike_ratio DESC NULLS LAST;
