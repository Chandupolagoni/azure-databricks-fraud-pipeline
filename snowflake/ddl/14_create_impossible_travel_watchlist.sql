-- MARTS.VW_IMPOSSIBLE_TRAVEL_WATCHLIST: flags an account transacting from a different
-- country_code than its immediately preceding transaction, too soon after it for the
-- account holder to plausibly have traveled between the two -- a classic signal of a
-- compromised card being used from a second location (in person or online with a
-- spoofed/foreign IP) while the legitimate holder is still active in the first.
--
-- This is a different axis from the existing watchlists: VW_ACCOUNT_VELOCITY_WATCHLIST and
-- VW_CARD_TESTING_WATCHLIST look at *how much/how often* an account transacts in a window,
-- VW_DORMANT_ACCOUNT_REACTIVATION_WATCHLIST looks at the *gap since* the last transaction --
-- neither looks at *where from*. A country change alone is routine for a traveling customer;
-- a country change inside a window too short for travel is not.
--
-- The 1h/3h thresholds are starting points, not tuned against real travel-time data for this
-- portfolio's countries -- a real deployment would likely key the cutoff off country-pair
-- distance (e.g. neighboring countries vs. opposite hemispheres) rather than one flat window,
-- and would want to exclude known non-travel explanations (a multi-country card program,
-- VPN-heavy e-commerce channels) before alerting fraud-ops.

USE SCHEMA FRAUD_PLATFORM.MARTS;

CREATE OR REPLACE VIEW VW_IMPOSSIBLE_TRAVEL_WATCHLIST AS
WITH txn_sequence AS (
  SELECT
    f.account_id,
    f.transaction_id,
    f.transaction_ts,
    f.amount,
    f.channel,
    f.country_code,
    LAG(f.transaction_ts)   OVER (
      PARTITION BY f.account_id ORDER BY f.transaction_ts
    )                                                                       AS prior_transaction_ts,
    LAG(f.country_code)     OVER (
      PARTITION BY f.account_id ORDER BY f.transaction_ts
    )                                                                       AS prior_country_code
  FROM FCT_TRANSACTIONS f
)
SELECT
  account_id,
  transaction_id                                                           AS flagged_transaction_id,
  transaction_ts                                                           AS flagged_ts,
  country_code                                                             AS flagged_country_code,
  prior_transaction_ts,
  prior_country_code,
  DATEDIFF(minute, prior_transaction_ts, transaction_ts)                   AS minutes_since_prior,
  amount                                                                   AS flagged_amount,
  channel                                                                  AS flagged_channel,
  CASE
    WHEN DATEDIFF(minute, prior_transaction_ts, transaction_ts) < 60  THEN 'CRITICAL'
    WHEN DATEDIFF(minute, prior_transaction_ts, transaction_ts) < 180 THEN 'ELEVATED'
    ELSE 'NORMAL'
  END                                                                       AS travel_risk_tier
FROM txn_sequence
WHERE prior_country_code IS NOT NULL
  AND country_code <> prior_country_code
  AND DATEDIFF(minute, prior_transaction_ts, transaction_ts) < 180
  AND transaction_ts >= DATEADD(day, -7, CURRENT_TIMESTAMP());

-- Fraud-ops triage queue: CRITICAL/ELEVATED rows, least travel time first (the least
-- plausible), then by flagged amount -- a near-zero gap paired with a large purchase is the
-- strongest combined signal of a compromised card being drained from a second location.
CREATE OR REPLACE VIEW VW_IMPOSSIBLE_TRAVEL_TRIAGE_QUEUE AS
SELECT *
FROM VW_IMPOSSIBLE_TRAVEL_WATCHLIST
WHERE travel_risk_tier IN ('CRITICAL', 'ELEVATED')
ORDER BY minutes_since_prior ASC, flagged_amount DESC;
