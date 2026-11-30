-- MARTS.VW_CARD_TESTING_WATCHLIST: short-window, low-dollar transaction burst detector.
--
-- VW_ACCOUNT_VELOCITY_WATCHLIST (08_create_account_velocity_watchlist.sql) already flags an
-- account's flagged-rate burst over a 7-day window, but a classic card-testing attack (a
-- stolen card run through a string of tiny authorizations across different merchants to
-- confirm it's still live, before the fraudster moves on to a large purchase) plays out in
-- minutes, not days -- it's usually over well before the next FRAUD_RISK_SCORES refresh ever
-- flags one of the individual transactions, and the small dollar amounts involved rarely
-- clear OUTLIER_ZSCORE_THRESHOLD in fraud_features.py, which is tuned to catch unusually
-- *large* transactions, not unusually *many small* ones. This view gives fraud-ops a short,
-- trailing window tuned to that cadence instead of waiting on the model to catch it.
--
-- A 1-hour window and a $2.00 ceiling are starting points, not tuned thresholds -- a real
-- deployment would calibrate both against the issuer's own authorization-hold minimums and
-- observed attack windows.

USE SCHEMA FRAUD_PLATFORM.MARTS;

CREATE OR REPLACE VIEW VW_CARD_TESTING_WATCHLIST AS
WITH trailing_1h AS (
  SELECT
    f.account_id,
    COUNT(*)                                       AS small_txn_count_1h,
    COUNT(DISTINCT f.merchant_id)                  AS distinct_merchants_1h,
    MIN(f.transaction_ts)                          AS first_small_txn_at,
    MAX(f.transaction_ts)                          AS last_small_txn_at,
    SUM(f.amount)                                  AS small_txn_volume_1h
  FROM FCT_TRANSACTIONS f
  WHERE f.transaction_ts >= DATEADD(hour, -1, CURRENT_TIMESTAMP())
    AND f.amount <= 2.00
  GROUP BY f.account_id
)
SELECT
  account_id,
  small_txn_count_1h,
  distinct_merchants_1h,
  first_small_txn_at,
  last_small_txn_at,
  small_txn_volume_1h,
  CASE
    WHEN small_txn_count_1h >= 5 AND distinct_merchants_1h >= 3 THEN 'HIGH'
    WHEN small_txn_count_1h >= 3 AND distinct_merchants_1h >= 2 THEN 'ELEVATED'
    ELSE 'NORMAL'
  END                                               AS card_testing_tier
FROM trailing_1h
WHERE small_txn_count_1h >= 2;

-- Fraud-ops triage queue: accounts flagged HIGH or ELEVATED, worst-first by distinct merchant
-- spread -- the strongest card-testing signal, since a rapid sequence of tiny, same-merchant
-- transactions is far more often a retry on a flaky terminal or a billing glitch than an
-- actual card-testing run.
CREATE OR REPLACE VIEW VW_CARD_TESTING_TRIAGE_QUEUE AS
SELECT *
FROM VW_CARD_TESTING_WATCHLIST
WHERE card_testing_tier IN ('HIGH', 'ELEVATED')
ORDER BY distinct_merchants_1h DESC, small_txn_count_1h DESC;
