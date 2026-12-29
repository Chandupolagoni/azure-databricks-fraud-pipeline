-- MARTS.VW_AMOUNT_DEVIATION_WATCHLIST: fraud-ops-queryable counterpart to the Databricks
-- `add_amount_deviation_feature` model feature -- flags an account's recent transaction(s)
-- whose amount is a statistical outlier against that same account's own trailing 30-day
-- spending pattern (more than OUTLIER_ZSCORE_THRESHOLD standard deviations above its 30-day
-- mean), using the identical 3.0 threshold and 30-day window so the two surfaces never
-- disagree on what counts as an outlier.
--
-- Every watchlist added so far looks at volume, cadence, dormancy, location, currency
-- spread, or the shape of the amount (round-dollar structuring) -- none look at a single
-- transaction's size relative to that specific account's own history. A $2,000 purchase on
-- an account that normally transacts in $20-$50 increments barely moves a 24h velocity sum
-- (it's one transaction) and isn't round enough to trip the structuring view, yet is
-- exactly the kind of signal this view is built to catch.
--
-- Accounts with fewer than two transactions in the trailing 30 days (stddev undefined) are
-- excluded rather than treated as an outlier by default, matching
-- `add_amount_deviation_feature`'s own null-safe behavior. The flagged-transaction window is
-- kept to the trailing 24h (on top of the 30-day baseline window) so this surfaces "what to
-- review today" rather than replaying every outlier an account has ever had.

USE SCHEMA FRAUD_PLATFORM.MARTS;

CREATE OR REPLACE VIEW VW_AMOUNT_DEVIATION_WATCHLIST AS
WITH trailing_30d AS (
  SELECT
    account_id,
    transaction_id,
    transaction_ts,
    amount,
    merchant_id,
    channel
  FROM FCT_TRANSACTIONS
  WHERE transaction_ts >= DATEADD(day, -30, CURRENT_TIMESTAMP())
),
account_stats AS (
  SELECT
    account_id,
    COUNT(*)      AS txn_count_30d,
    AVG(amount)   AS amount_mean_30d,
    STDDEV(amount) AS amount_stddev_30d
  FROM trailing_30d
  GROUP BY account_id
  HAVING COUNT(*) >= 2
),
flagged_txns AS (
  SELECT
    t.account_id,
    t.transaction_id,
    t.transaction_ts,
    t.amount,
    t.merchant_id,
    t.channel,
    s.amount_mean_30d,
    s.amount_stddev_30d,
    (t.amount - s.amount_mean_30d) / NULLIF(s.amount_stddev_30d, 0) AS amount_zscore_30d
  FROM trailing_30d t
  JOIN account_stats s ON s.account_id = t.account_id
  WHERE t.transaction_ts >= DATEADD(hour, -24, CURRENT_TIMESTAMP())
    AND s.amount_stddev_30d > 0
)
SELECT
  account_id,
  transaction_id,
  transaction_ts,
  amount,
  merchant_id,
  channel,
  ROUND(amount_mean_30d, 2)   AS amount_mean_30d,
  ROUND(amount_stddev_30d, 2) AS amount_stddev_30d,
  ROUND(amount_zscore_30d, 2) AS amount_zscore_30d,
  CASE
    WHEN amount_zscore_30d >= 5 THEN 'HIGH'
    WHEN amount_zscore_30d >= 3 THEN 'ELEVATED'
    ELSE 'NORMAL'
  END AS deviation_risk_tier
FROM flagged_txns
WHERE amount_zscore_30d >= 3;

-- Fraud-ops triage queue: ELEVATED/HIGH rows, highest z-score first -- an analyst goes
-- straight from "this account just made an unusually large transaction" to the exact
-- transaction, amount, and merchant to pull up, without recomputing the 30-day baseline by
-- hand.
CREATE OR REPLACE VIEW VW_AMOUNT_DEVIATION_TRIAGE_QUEUE AS
SELECT *
FROM VW_AMOUNT_DEVIATION_WATCHLIST
WHERE deviation_risk_tier IN ('ELEVATED', 'HIGH')
ORDER BY amount_zscore_30d DESC;
