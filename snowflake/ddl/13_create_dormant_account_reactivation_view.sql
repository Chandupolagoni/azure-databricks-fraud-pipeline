-- MARTS.VW_DORMANT_ACCOUNT_REACTIVATION_WATCHLIST: flags a transaction landing after a long
-- silent gap on that account.
--
-- VW_ACCOUNT_VELOCITY_WATCHLIST (08_create_account_velocity_watchlist.sql) and
-- VW_CARD_TESTING_WATCHLIST (12_create_card_testing_watchlist.sql) both look for unusual
-- *activity within* a trailing window, but say nothing about an account that was silent for
-- months and then suddenly transacts again -- a classic account-takeover pattern (a
-- fraudster gaining access to a dormant or forgotten account) that a velocity-style view
-- can't catch, since there's no prior-window activity to compare against. This view instead
-- looks at the gap *since* each account's previous transaction, independent of any fixed
-- window, and surfaces only the reactivations that happened recently (trailing 7 days) so
-- fraud-ops isn't reviewing a reactivation from months ago that's long since settled.
--
-- 60/180-day dormancy tiers and the 7-day recency cutoff are starting points, not tuned
-- thresholds -- a real deployment would calibrate against this portfolio's actual observed
-- account activity cadence (e.g. whether DIM_CUSTOMER includes low-frequency account types
-- where a 60-day gap is routine rather than notable).

USE SCHEMA FRAUD_PLATFORM.MARTS;

CREATE OR REPLACE VIEW VW_DORMANT_ACCOUNT_REACTIVATION_WATCHLIST AS
WITH txn_gaps AS (
  SELECT
    f.account_id,
    f.transaction_id,
    f.transaction_ts,
    f.amount,
    f.merchant_id,
    LAG(f.transaction_ts) OVER (
      PARTITION BY f.account_id ORDER BY f.transaction_ts
    )                                                                       AS prior_transaction_ts
  FROM FCT_TRANSACTIONS f
)
SELECT
  account_id,
  transaction_id                                                           AS reactivation_transaction_id,
  transaction_ts                                                           AS reactivation_ts,
  prior_transaction_ts,
  DATEDIFF(day, prior_transaction_ts, transaction_ts)                      AS dormant_days,
  amount                                                                   AS reactivation_amount,
  merchant_id                                                              AS reactivation_merchant_id,
  CASE
    WHEN DATEDIFF(day, prior_transaction_ts, transaction_ts) >= 180 THEN 'HIGH'
    WHEN DATEDIFF(day, prior_transaction_ts, transaction_ts) >= 60 THEN 'ELEVATED'
    ELSE 'NORMAL'
  END                                                                       AS dormancy_tier
FROM txn_gaps
WHERE prior_transaction_ts IS NOT NULL
  AND DATEDIFF(day, prior_transaction_ts, transaction_ts) >= 60
  AND transaction_ts >= DATEADD(day, -7, CURRENT_TIMESTAMP());

-- Fraud-ops triage queue: reactivations flagged HIGH or ELEVATED, longest-dormant first, then
-- by reactivation amount -- a long-dormant account reactivating with a large first purchase is
-- the strongest combined signal of the two.
CREATE OR REPLACE VIEW VW_DORMANT_ACCOUNT_REACTIVATION_TRIAGE_QUEUE AS
SELECT *
FROM VW_DORMANT_ACCOUNT_REACTIVATION_WATCHLIST
WHERE dormancy_tier IN ('HIGH', 'ELEVATED')
ORDER BY dormant_days DESC, reactivation_amount DESC;
