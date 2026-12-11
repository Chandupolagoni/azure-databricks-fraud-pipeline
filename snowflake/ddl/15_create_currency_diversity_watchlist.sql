-- MARTS.VW_CURRENCY_DIVERSITY_WATCHLIST: fraud-ops-queryable counterpart to the
-- `add_currency_diversity_feature` model feature added in
-- `databricks/src/transformations/fraud_features.py` (2026-12-08's currency-diversity
-- feature). That feature lands `distinct_currencies_24h`/`is_multi_currency_24h` in the
-- Gold feature table the model trains and scores against, but fraud-ops has no way to query
-- "which accounts are tripping this signal right now" without a notebook -- every other
-- behavioral signal already has a MARTS-side watchlist (velocity, card-testing, dormancy,
-- impossible-travel) fraud-ops can hit directly from a BI tool or `SELECT *`; currency
-- diversity didn't. This view recomputes the same trailing-24h distinct-currency count
-- directly off `FCT_TRANSACTIONS` so it stays queryable even for an account the batch
-- feature job hasn't rerun for yet, rather than reading the Gold feature table through an
-- external stage.
--
-- Unlike the impossible-travel view (14_create_impossible_travel_watchlist.sql), which
-- looks at a *sequential* country change between two consecutive transactions, this counts
-- distinct currencies across the whole trailing window with no ordering assumption -- the
-- same gap it closes against `add_geo_velocity_feature` on the Databricks side: activity
-- spread across several currencies in parallel, interleaved with the account's own
-- legitimate transactions, can dodge a consecutive-pair check entirely.

USE SCHEMA FRAUD_PLATFORM.MARTS;

CREATE OR REPLACE VIEW VW_CURRENCY_DIVERSITY_WATCHLIST AS
WITH trailing_24h AS (
  SELECT
    f.account_id,
    COUNT(DISTINCT f.currency)                                      AS distinct_currencies_24h,
    COUNT(*)                                                        AS txn_count_24h,
    SUM(f.amount)                                                   AS txn_volume_24h,
    MAX(f.transaction_ts)                                           AS last_transaction_ts,
    ARRAY_AGG(DISTINCT f.currency) WITHIN GROUP (ORDER BY f.currency) AS currencies_seen
  FROM FCT_TRANSACTIONS f
  WHERE f.transaction_ts >= DATEADD(hour, -24, CURRENT_TIMESTAMP())
  GROUP BY f.account_id
)
SELECT
  account_id,
  distinct_currencies_24h,
  txn_count_24h,
  txn_volume_24h,
  last_transaction_ts,
  currencies_seen,
  CASE
    WHEN distinct_currencies_24h >= 5 THEN 'HIGH'
    WHEN distinct_currencies_24h >= 3 THEN 'ELEVATED'
    ELSE 'NORMAL'
  END                                                                AS currency_diversity_tier
FROM trailing_24h
WHERE distinct_currencies_24h >= 3;

-- Fraud-ops triage queue: HIGH rows first (the widest currency spread), then by transaction
-- volume -- a wide currency spread paired with a large trailing-24h volume is the stronger
-- combined signal of a card being drained across several storefronts/regions at once rather
-- than one legitimate multi-currency traveler.
CREATE OR REPLACE VIEW VW_CURRENCY_DIVERSITY_TRIAGE_QUEUE AS
SELECT *
FROM VW_CURRENCY_DIVERSITY_WATCHLIST
WHERE currency_diversity_tier = 'HIGH'
ORDER BY distinct_currencies_24h DESC, txn_volume_24h DESC;
