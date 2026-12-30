-- MARTS.VW_MERCHANT_CATEGORY_DIVERSITY_WATCHLIST: fraud-ops-queryable counterpart to the
-- `add_merchant_category_diversity_feature` model feature added in
-- `databricks/src/transformations/fraud_features.py` (2026-12-25's merchant-category-diversity
-- feature). That feature lands `distinct_merchant_categories_24h`/`is_wide_merchant_category_spread_24h`
-- in the Gold feature table the model trains and scores against, but fraud-ops has no way to
-- query "which accounts are tripping this signal right now" without a notebook -- every other
-- behavioral signal already has a MARTS-side watchlist (velocity, card-testing, dormancy,
-- impossible-travel, currency-diversity, round-amount, IP/device-reuse, new-device-for-account);
-- merchant-category diversity didn't. This view recomputes the same trailing-24h
-- distinct-merchant-category count directly off `FCT_TRANSACTIONS`, mirroring
-- `15_create_currency_diversity_watchlist.sql`'s shape and windowing exactly so the two
-- surfaces (model feature, fraud-ops watchlist) never disagree on what counts as "recent".
--
-- `VW_CURRENCY_DIVERSITY_WATCHLIST` already looks at currency spread, and
-- `VW_IMPOSSIBLE_TRAVEL_TRIAGE_QUEUE` looks at consecutive country changes, but neither says
-- anything about an account spreading its spend across many unrelated merchant *categories*
-- in a short window -- a classic pattern once a stolen card clears its first test
-- authorization and gets run through whatever a fraudster can reach next (gas, electronics,
-- a wire-transfer-adjacent service, jewelry), rather than the handful of categories a single
-- legitimate cardholder's own routine normally touches in a day.

USE SCHEMA FRAUD_PLATFORM.MARTS;

CREATE OR REPLACE VIEW VW_MERCHANT_CATEGORY_DIVERSITY_WATCHLIST AS
WITH trailing_24h AS (
  SELECT
    f.account_id,
    COUNT(DISTINCT f.merchant_category)                                          AS distinct_merchant_categories_24h,
    COUNT(*)                                                                      AS txn_count_24h,
    SUM(f.amount)                                                                 AS txn_volume_24h,
    MAX(f.transaction_ts)                                                         AS last_transaction_ts,
    ARRAY_AGG(DISTINCT f.merchant_category) WITHIN GROUP (ORDER BY f.merchant_category) AS merchant_categories_seen
  FROM FCT_TRANSACTIONS f
  WHERE f.transaction_ts >= DATEADD(hour, -24, CURRENT_TIMESTAMP())
  GROUP BY f.account_id
)
SELECT
  account_id,
  distinct_merchant_categories_24h,
  txn_count_24h,
  txn_volume_24h,
  last_transaction_ts,
  merchant_categories_seen,
  CASE
    WHEN distinct_merchant_categories_24h >= 7 THEN 'HIGH'
    WHEN distinct_merchant_categories_24h >= 5 THEN 'ELEVATED'
    ELSE 'NORMAL'
  END                                                                            AS merchant_category_diversity_tier
FROM trailing_24h
WHERE distinct_merchant_categories_24h >= 5;

-- Fraud-ops triage queue: HIGH rows first (the widest category spread), then by transaction
-- volume -- a wide category spread paired with a large trailing-24h volume is the stronger
-- combined signal of a card being run across many unrelated storefronts at once rather than
-- one legitimate cardholder's varied errands.
CREATE OR REPLACE VIEW VW_MERCHANT_CATEGORY_DIVERSITY_TRIAGE_QUEUE AS
SELECT *
FROM VW_MERCHANT_CATEGORY_DIVERSITY_WATCHLIST
WHERE merchant_category_diversity_tier = 'HIGH'
ORDER BY distinct_merchant_categories_24h DESC, txn_volume_24h DESC;
