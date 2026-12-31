# Data Dictionary

## Silver: `curated/silver/transactions`

| Column | Type | Description |
|---|---|---|
| transaction_id | string | Unique transaction identifier (business key) |
| account_id | string | Customer account identifier |
| card_number_token | string | SHA-256 tokenized card number (raw PAN never persisted past Bronze) |
| merchant_id | string | Merchant identifier |
| merchant_category | string | Merchant category code (MCC-style grouping) |
| amount | decimal(18,2) | Transaction amount in `currency` |
| currency | string | ISO 4217 currency code |
| transaction_ts | timestamp | Transaction timestamp (UTC) |
| transaction_date | date | Derived date partition column |
| channel | string | `card-present`, `card-not-present`, `digital`, `atm` |
| device_id | string | Device fingerprint (digital channel only) |
| ip_address | string | Client IP (digital channel only) |
| country_code | string | ISO 3166-1 alpha-2 country of transaction |

## Gold: `curated/gold/fraud_features`

| Column | Type | Description |
|---|---|---|
| txn_count_1h / txn_amount_sum_1h | number / decimal | Trailing 1-hour transaction velocity per account |
| txn_count_24h / txn_amount_sum_24h | number / decimal | Trailing 24-hour transaction velocity per account |
| is_impossible_travel | boolean | Country changed faster than physically plausible since prior transaction |
| is_amount_outlier | boolean | Transaction amount more than 3 standard deviations above this account's trailing 30-day mean |
| distinct_accounts_per_device_24h | number | Distinct accounts seen on the same device in trailing 24h (shared-device signal) |
| distinct_accounts_per_ip_24h | number | Distinct accounts seen on the same IP address in trailing 24h (shared-infrastructure signal; covers channels with no device_id) |
| merchant_risk_score | float | Historical chargeback-rate-derived merchant category risk score (0–1) |
| account_merchant_txn_seq | number | Cumulative count of this account's transactions with this specific merchant, including the current one |
| is_first_time_merchant | boolean | `True` when this is the account's first-ever transaction with this merchant (`account_merchant_txn_seq == 1`) |
| is_round_amount | boolean | `True` when the amount is a positive multiple of 50 with no cents (e.g. $100.00, $500.00) -- a structuring/card-testing signal |
| round_amount_rate_7d | float | Trailing 7-day fraction of this account's transactions flagged `is_round_amount` |
| account_device_txn_seq | number | Cumulative count of this account's transactions from this specific device, including the current one (`NULL` when `device_id` is null) |
| is_new_device_for_account | boolean | `True` when this is the account's first-ever transaction from this device (`account_device_txn_seq == 1`); always `False` when `device_id` is null |
| is_night_transaction | boolean | `True` when the transaction's local hour falls in the overnight window (`NIGHT_HOUR_START`-`NIGHT_HOUR_END`, 1am-5am) |
| night_transaction_rate_7d | float | Trailing 7-day fraction of this account's transactions flagged `is_night_transaction` |
| distinct_currencies_24h | number | Count of distinct `currency` values this account has transacted in over the trailing 24h |
| is_multi_currency_24h | boolean | `True` when `distinct_currencies_24h` is at or above `MULTI_CURRENCY_THRESHOLD` (3) |
| distinct_merchant_categories_24h | number | Count of distinct `merchant_category` values this account has transacted in over the trailing 24h |
| is_wide_merchant_category_spread_24h | boolean | `True` when `distinct_merchant_categories_24h` is at or above `MERCHANT_CATEGORY_DIVERSITY_THRESHOLD` (5) |

## Snowflake: `MARTS.FCT_TRANSACTIONS`, `MARTS.FRAUD_RISK_SCORES`

See DDL in `snowflake/ddl/04_create_marts.sql` for full column definitions. `FRAUD_RISK_SCORES.p_fraud` is the model's predicted fraud probability (0–1); `is_flagged` is `p_fraud >= 0.5` at the current decision threshold (see `ml/models/model_card.md`).

## Snowflake: `MARTS.VW_MERCHANT_RISK_SUMMARY`, `MARTS.VW_MERCHANT_RISK_TRIAGE_QUEUE`

Per-merchant rollup joining the static `DIM_MERCHANT.merchant_risk_score` against a rolling
trailing-30-day flagged rate computed from `FCT_TRANSACTIONS`/`FRAUD_RISK_SCORES`. See DDL in
`snowflake/ddl/06_create_merchant_risk_view.sql`.

| Column | Type | Description |
|---|---|---|
| historical_risk_score | float | Static, offline-recomputed `DIM_MERCHANT.merchant_risk_score` |
| flagged_rate_30d | float | Trailing 30-day share of this merchant's transactions flagged by the model |
| risk_score_divergence | float | `flagged_rate_30d - historical_risk_score`; large positive values mean live risk has outrun the static score |
| risk_tier | string | `INSUFFICIENT_VOLUME` (<20 txns in window), `NORMAL`, `ELEVATED` (>=0.03), or `HIGH` (>=0.10) flagged rate |

`VW_MERCHANT_RISK_TRIAGE_QUEUE` is `VW_MERCHANT_RISK_SUMMARY` filtered to `ELEVATED`/`HIGH` and
sorted worst-first — see `docs/runbook.md`'s Daily operation section.

## Snowflake: `MARTS.VW_ACCOUNT_VELOCITY_WATCHLIST`, `MARTS.VW_ACCOUNT_VELOCITY_TRIAGE_QUEUE`

Per-account rollup joining the static `DIM_CUSTOMER.risk_segment` against a rolling
trailing-7-day flagged rate and transaction velocity computed from
`FCT_TRANSACTIONS`/`FRAUD_RISK_SCORES`. See DDL in
`snowflake/ddl/08_create_account_velocity_watchlist.sql`.

| Column | Type | Description |
|---|---|---|
| historical_risk_segment | string | Static, offline-recomputed `DIM_CUSTOMER.risk_segment` |
| distinct_merchants_7d | number | Distinct merchants this account transacted with in the trailing 7 days (card-testing / account-takeover signal) |
| flagged_rate_7d | float | Trailing 7-day share of this account's transactions flagged by the model |
| velocity_tier | string | `INSUFFICIENT_VOLUME` (<5 txns in window), `NORMAL`, `ELEVATED` (>=0.10), or `HIGH` (>=0.25) flagged rate |

`VW_ACCOUNT_VELOCITY_TRIAGE_QUEUE` is `VW_ACCOUNT_VELOCITY_WATCHLIST` filtered to
`ELEVATED`/`HIGH`, sorted worst-first with distinct merchant spread as a tiebreaker — see
`docs/runbook.md`'s Daily operation section.

## Snowflake: `RAW.RAW_CHARGEBACK_OUTCOMES`, `MARTS.CONFIRMED_FRAUD_OUTCOMES`

Card-network chargeback/dispute settlement feed and the ground-truth table it reconciles into.
See DDL in `snowflake/ddl/07_create_chargeback_outcomes_feed.sql` and
`snowflake/ddl/05_create_fraud_outcomes.sql`, and the merge logic in
`snowflake/procedures/sp_reconcile_fraud_outcomes.sql`.

| Column | Type | Description |
|---|---|---|
| network | string | Card network that filed the dispute (`VISA`, `MASTERCARD`, `AMEX`, `DISCOVER`) |
| outcome | string | Dispute resolution (`MERCHANT_WON`, `MERCHANT_LOST`, `WITHDRAWN`) — not itself a fraud signal |
| is_fraud_confirmed | boolean | Issuer-confirmed fraud outcome, distinct from a non-fraud dispute such as a billing error |
| resolved_at | timestamp | When the issuer closed out the dispute; `NULL` while still open |
| outcome_source (MARTS) | string | `'chargeback:<network>'` for every row reconciled through this feed |

`CONFIRMED_FRAUD_OUTCOMES` only gains a row once a transaction both exists in
`FCT_TRANSACTIONS` and has a `resolved_at` chargeback outcome — see `docs/runbook.md`'s Daily
operation section for the reconciliation cadence.

## Snowflake: `MARTS.VW_DAILY_MODEL_CONFUSION_MATRIX`, `MARTS.VW_MODEL_PRECISION_RECALL_TREND_30D`

Daily confusion-matrix counts and precision/recall/false-positive-rate, grouped by
`reconciled_date` and `model_version`, over the same reconciled population
`ml/src/monitor_drift.py`'s live AUC-PR check scores against
(`VW_RECONCILED_SCORED_TRANSACTIONS`). See DDL in
`snowflake/ddl/09_create_model_confusion_matrix_view.sql`.

| Column | Type | Description |
|---|---|---|
| reconciled_date | date | Day the chargeback/dispute outcome was reconciled (not when the transaction was scored) |
| true_positives / false_positives | number | Flagged transactions that were / weren't confirmed fraud |
| false_negatives / true_negatives | number | Unflagged transactions that were / weren't confirmed fraud |
| precision_score | float | `true_positives / (true_positives + false_positives)` |
| recall_score | float | `true_positives / (true_positives + false_negatives)` |
| false_positive_rate | float | `false_positives / (false_positives + true_negatives)` |

`VW_MODEL_PRECISION_RECALL_TREND_30D` is `VW_DAILY_MODEL_CONFUSION_MATRIX` filtered to the
trailing 30 days, sorted most-recent-first — see `docs/runbook.md`'s Daily operation section.

## Snowflake: `MARTS.VW_CHARGEBACK_RECONCILIATION_AGING`, `MARTS.VW_CHARGEBACK_RECONCILIATION_SLA_BREACH_QUEUE`

Backlog of open (unresolved) chargeback/dispute rows from `RAW.RAW_CHARGEBACK_OUTCOMES`,
aged against the T+30 to T+90 day resolution window noted in
`snowflake/ddl/07_create_chargeback_outcomes_feed.sql`. See DDL in
`snowflake/ddl/10_create_chargeback_reconciliation_lag_view.sql`.

| Column | Type | Description |
|---|---|---|
| days_open | number | Days since `filed_at`, as of now |
| awaiting_transaction_ingest | boolean | `TRUE` if no matching `FCT_TRANSACTIONS` row exists yet — `SP_RECONCILE_FRAUD_OUTCOMES` skips these every run until ingestion catches up, so this can never resolve on its own |
| aging_tier | string | `RECENT` (<30 days open), `WITHIN_EXPECTED_RANGE` (30-89 days), or `SLA_BREACH` (>=90 days) |

`VW_CHARGEBACK_RECONCILIATION_SLA_BREACH_QUEUE` is `VW_CHARGEBACK_RECONCILIATION_AGING`
filtered to `SLA_BREACH` or `awaiting_transaction_ingest`, sorted oldest-first — see
`docs/runbook.md`'s Daily operation section.

## Snowflake: `MARTS.VW_TASK_FAILURE_MONITOR`, `MARTS.VW_TASK_FAILURE_CASCADE_CHECK`

Trailing-7-day failed-run history for the three warehouse-side tasks
(`TASK_REFRESH_MARTS`, `TASK_REFRESH_FRAUD_SCORES`, `TASK_RECONCILE_FRAUD_OUTCOMES`),
pulled from `SNOWFLAKE.ACCOUNT_USAGE.TASK_HISTORY`. See DDL in
`snowflake/ddl/11_create_task_failure_monitor_view.sql`.

| Column | Type | Description |
|---|---|---|
| task_name | string | One of the three monitored task names |
| state | string | Always `FAILED` in this view (successful/skipped runs are excluded) |
| error_code / error_message | string | The Snowflake error surfaced by the failed run |
| scheduled_time / query_start_time / completed_time | timestamp | Lifecycle timestamps for the failed run |
| graph_run_group_id | string | Groups all tasks executed as part of the same DAG run, used by `VW_TASK_FAILURE_CASCADE_CHECK` below |

`VW_TASK_FAILURE_CASCADE_CHECK` joins `VW_TASK_FAILURE_MONITOR` against itself by
`graph_run_group_id` to flag the case where `TASK_REFRESH_MARTS` failed and
`TASK_REFRESH_FRAUD_SCORES` consequently never ran (its `AFTER` dependency was never
satisfied, so it produces no row of its own rather than a second failure) — see
`docs/runbook.md`'s Daily operation section.

## Snowflake: `MARTS.VW_CARD_TESTING_WATCHLIST`, `MARTS.VW_CARD_TESTING_TRIAGE_QUEUE`

Trailing-1-hour burst detector for low-dollar transactions (`<= $2.00`) spread across
multiple merchants per account -- the short-window, low-dollar counterpart to
`VW_ACCOUNT_VELOCITY_WATCHLIST`'s 7-day flagged-rate view, tuned for the minutes-long
cadence of a card-testing attack rather than a multi-day fraud burst. See DDL in
`snowflake/ddl/12_create_card_testing_watchlist.sql`.

| Column | Type | Description |
|---|---|---|
| small_txn_count_1h | number | Transactions `<= $2.00` from this account in the trailing hour |
| distinct_merchants_1h | number | Distinct merchants those small transactions hit -- the stronger of the two card-testing signals |
| first_small_txn_at / last_small_txn_at | timestamp | Span of the small-transaction burst within the window |
| card_testing_tier | string | `NORMAL`, `ELEVATED` (>=3 txns across >=2 merchants), or `HIGH` (>=5 txns across >=3 merchants) |

`VW_CARD_TESTING_TRIAGE_QUEUE` is `VW_CARD_TESTING_WATCHLIST` filtered to
`ELEVATED`/`HIGH`, sorted by distinct merchant spread then transaction count -- see
`docs/runbook.md`'s Daily operation section.

## Snowflake: `MARTS.VW_DORMANT_ACCOUNT_REACTIVATION_WATCHLIST`, `MARTS.VW_DORMANT_ACCOUNT_REACTIVATION_TRIAGE_QUEUE`

Flags a transaction that landed after a long silent gap on that account -- independent of any
fixed trailing window, unlike the velocity/card-testing views above, since the signal here is
the *gap itself*, not activity within a window. Recency-filtered to reactivations in the
trailing 7 days. See DDL in `snowflake/ddl/13_create_dormant_account_reactivation_view.sql`.

| Column | Type | Description |
|---|---|---|
| reactivation_transaction_id | string | The transaction that broke the dormancy gap |
| reactivation_ts | timestamp | When the reactivating transaction occurred |
| prior_transaction_ts | timestamp | This account's previous transaction, before the gap |
| dormant_days | number | Days between `prior_transaction_ts` and `reactivation_ts` |
| reactivation_amount | decimal | Amount of the reactivating transaction |
| dormancy_tier | string | `NORMAL`, `ELEVATED` (>=60 days dormant), or `HIGH` (>=180 days dormant) |

`VW_DORMANT_ACCOUNT_REACTIVATION_TRIAGE_QUEUE` is the watchlist filtered to `ELEVATED`/`HIGH`,
sorted by `dormant_days` then `reactivation_amount` -- see `docs/runbook.md`'s Daily operation
section.

## Snowflake: `MARTS.VW_CURRENCY_DIVERSITY_WATCHLIST`, `MARTS.VW_CURRENCY_DIVERSITY_TRIAGE_QUEUE`

Fraud-ops-queryable counterpart to the Databricks `add_currency_diversity_feature` model
feature (2026-12-08) -- flags an account transacting in 3+ distinct currencies in the
trailing 24h, with no ordering assumption between transactions (unlike the impossible-travel
view below, which only looks at consecutive pairs). See DDL in
`snowflake/ddl/15_create_currency_diversity_watchlist.sql`.

| Column | Type | Description |
|---|---|---|
| account_id | string | The account being evaluated |
| distinct_currencies_24h | number | Distinct `currency` values across the trailing 24h |
| txn_count_24h | number | Transaction count across the trailing 24h |
| txn_volume_24h | decimal | Summed transaction amount across the trailing 24h |
| last_transaction_ts | timestamp | Most recent transaction in the window |
| currencies_seen | array | The distinct currency codes themselves, sorted |
| currency_diversity_tier | string | `ELEVATED` (>=3 currencies) or `HIGH` (>=5 currencies) |

`VW_CURRENCY_DIVERSITY_TRIAGE_QUEUE` is the watchlist filtered to `HIGH`, sorted by
`distinct_currencies_24h` then `txn_volume_24h`, both descending -- see `docs/runbook.md`'s
Daily operation section.

## Snowflake: `MARTS.VW_ROUND_AMOUNT_STRUCTURING_WATCHLIST`, `MARTS.VW_ROUND_AMOUNT_STRUCTURING_TRIAGE_QUEUE`

Fraud-ops-queryable counterpart to the Databricks `add_round_amount_feature` model feature --
flags an account running a trailing 7-day burst of round-dollar transactions (exact multiples
of $50, no cents), the classic structuring / card-testing amount pattern. Unlike the
velocity/card-testing/dormancy/travel/currency views above, this is the only one that looks at
the *shape* of the amount itself rather than how much, how often, how long since, or where
from. See DDL in `snowflake/ddl/16_create_round_amount_structuring_watchlist.sql`.

| Column | Type | Description |
|---|---|---|
| account_id | string | The account being evaluated |
| txn_count_7d | number | Total transaction count across the trailing 7 days |
| round_amount_count_7d | number | Count of round-dollar ($50-multiple, no cents) transactions in the window |
| round_amount_rate_7d | decimal | `round_amount_count_7d` / `txn_count_7d` |
| last_round_amount_ts | timestamp | Most recent round-dollar transaction, if any |
| last_transaction_ts | timestamp | Most recent transaction of any kind |
| structuring_risk_tier | string | `NORMAL`, `ELEVATED` (>=3 round txns, >=30% rate), or `HIGH` (>=5 round txns, >=50% rate) |

`VW_ROUND_AMOUNT_STRUCTURING_TRIAGE_QUEUE` is the watchlist filtered to `ELEVATED`/`HIGH`,
sorted by `round_amount_count_7d` then `round_amount_rate_7d`, both descending -- see
`docs/runbook.md`'s Daily operation section.

## Snowflake: `MARTS.VW_IP_REUSE_WATCHLIST`, `MARTS.VW_IP_REUSE_TRIAGE_QUEUE`

Fraud-ops-queryable counterpart to the Databricks `add_ip_reuse_feature` model feature --
flags IP addresses shared by several distinct accounts in a trailing 24h window (a ring
working several stolen accounts from one NAT'd IP or VPN exit node). Sourced from
`RAW.RAW_TRANSACTIONS` rather than `MARTS.FCT_TRANSACTIONS`, since `ip_address` does not
survive into the curated fact table. See DDL in `snowflake/ddl/17_create_ip_reuse_watchlist.sql`.

`VW_IP_REUSE_WATCHLIST` (one row per IP address):

| Column | Type | Description |
|---|---|---|
| ip_address | string | The shared IP address being evaluated |
| distinct_accounts_24h | number | Distinct `account_id`s transacting from this IP in the trailing 24h |
| txn_count_24h | number | Total transaction count from this IP in the window |
| last_transaction_ts | timestamp | Most recent transaction from this IP |
| ip_reuse_risk_tier | string | `NORMAL`, `ELEVATED` (>=3 distinct accounts), or `HIGH` (>=5 distinct accounts) |

`VW_IP_REUSE_TRIAGE_QUEUE` joins `ELEVATED`/`HIGH` IPs back to the individual transactions
and accounts that shared them, sorted by `distinct_accounts_24h` then transaction time, both
descending -- so an analyst goes straight from "this IP is hot" to "these are the accounts to
pull up" -- see `docs/runbook.md`'s Daily operation section.

## Snowflake: `MARTS.VW_DEVICE_REUSE_WATCHLIST`, `MARTS.VW_DEVICE_REUSE_TRIAGE_QUEUE`

Fraud-ops-queryable counterpart to the Databricks `add_device_reuse_feature` model feature --
flags devices shared by several distinct accounts in a trailing 24h window (a ring working
several stolen accounts from one device). Sourced from `RAW.RAW_TRANSACTIONS` rather than
`MARTS.FCT_TRANSACTIONS`, since `device_id` does not survive into the curated fact table,
same as `ip_address`. Risk tiers are set one notch lower than
`VW_IP_REUSE_WATCHLIST`'s (ELEVATED at 2 distinct accounts, HIGH at 4) since a device
fingerprint is a much harder thing for two unrelated cardholders to share legitimately than
an IP address. See DDL in `snowflake/ddl/18_create_device_reuse_watchlist.sql`.

`VW_DEVICE_REUSE_WATCHLIST` (one row per device):

| Column | Type | Description |
|---|---|---|
| device_id | string | The shared device fingerprint being evaluated |
| distinct_accounts_24h | number | Distinct `account_id`s transacting from this device in the trailing 24h |
| txn_count_24h | number | Total transaction count from this device in the window |
| last_transaction_ts | timestamp | Most recent transaction from this device |
| device_reuse_risk_tier | string | `NORMAL`, `ELEVATED` (>=2 distinct accounts), or `HIGH` (>=4 distinct accounts) |

`VW_DEVICE_REUSE_TRIAGE_QUEUE` joins `ELEVATED`/`HIGH` devices back to the individual
transactions and accounts that shared them, sorted by `distinct_accounts_24h` then
transaction time, both descending -- so an analyst goes straight from "this device is hot"
to "these are the accounts to pull up" -- see `docs/runbook.md`'s Daily operation section.

## Snowflake: `MARTS.VW_IMPOSSIBLE_TRAVEL_WATCHLIST`, `MARTS.VW_IMPOSSIBLE_TRAVEL_TRIAGE_QUEUE`

Flags a transaction whose `country_code` differs from the same account's immediately
preceding transaction, landing too soon after it (<3h) for plausible travel between the two
-- unlike the velocity/card-testing/dormancy views above, this looks at *where from*, not how
much, how often, or how long since. See DDL in
`snowflake/ddl/14_create_impossible_travel_watchlist.sql`.

| Column | Type | Description |
|---|---|---|
| flagged_transaction_id | string | The transaction that triggered the flag |
| flagged_ts | timestamp | When the flagged transaction occurred |
| flagged_country_code | string | Country of the flagged transaction |
| prior_transaction_ts | timestamp | This account's previous transaction |
| prior_country_code | string | Country of the previous transaction |
| minutes_since_prior | number | Minutes between the two transactions |
| flagged_amount | decimal | Amount of the flagged transaction |
| flagged_channel | string | Channel of the flagged transaction |
| travel_risk_tier | string | `NORMAL`, `ELEVATED` (<3h gap), or `CRITICAL` (<1h gap) |

`VW_IMPOSSIBLE_TRAVEL_TRIAGE_QUEUE` is the watchlist filtered to `ELEVATED`/`CRITICAL`, sorted
by `minutes_since_prior` ascending then `flagged_amount` descending -- see
`docs/runbook.md`'s Daily operation section.

## Snowflake: `MARTS.VW_MERCHANT_VOLUME_SPIKE_WATCHLIST`, `MARTS.VW_MERCHANT_VOLUME_SPIKE_TRIAGE_QUEUE`

Flags a merchant whose trailing-1-hour transaction count is running far hotter than its own
trailing-7-day average hourly volume -- unlike `VW_MERCHANT_RISK_SUMMARY`'s 30-day flagged-rate
view, this is driven by raw volume against the merchant's own baseline, not a flagged rate, and
is the first watchlist driven by the merchant side rather than a single account's behavior. See
DDL in `snowflake/ddl/19_create_merchant_volume_spike_watchlist.sql`.

| Column | Type | Description |
|---|---|---|
| merchant_id | string | Merchant identifier |
| merchant_category | string | Merchant category code |
| txn_count_7d | number | Total transaction count over the trailing 7 days |
| avg_hourly_txn_count_7d | float | `txn_count_7d` averaged over 168 hours -- the merchant's own baseline |
| txn_count_1h | number | Transaction count in the trailing 1 hour |
| distinct_accounts_1h | number | Distinct accounts transacting at this merchant in the trailing 1 hour |
| txn_volume_1h | decimal | Transaction amount sum in the trailing 1 hour |
| hourly_spike_ratio | float | `txn_count_1h` divided by `avg_hourly_txn_count_7d` |
| spike_tier | string | `INSUFFICIENT_BASELINE` (<1 txn/hour baseline), `NORMAL`, `ELEVATED` (>=5 txns/hour and >=3x baseline), or `HIGH` (>=10 txns/hour and >=5x baseline) |

`VW_MERCHANT_VOLUME_SPIKE_TRIAGE_QUEUE` is the watchlist filtered to `ELEVATED`/`HIGH`, sorted by
`hourly_spike_ratio` descending -- see `docs/runbook.md`'s Daily operation section.

## Snowflake: `MARTS.VW_NEW_DEVICE_FOR_ACCOUNT_WATCHLIST`, `MARTS.VW_NEW_DEVICE_FOR_ACCOUNT_TRIAGE_QUEUE`

Fraud-ops-queryable counterpart to the Databricks `add_new_device_for_account_feature` model
feature -- flags an account transacting from several brand-new devices in a trailing 48h
window (an account-takeover pattern: a stolen credential set used on the fraudster's own
device for the first time). Sourced from `RAW.RAW_TRANSACTIONS` rather than
`MARTS.FCT_TRANSACTIONS`, since `device_id` does not survive into the curated fact table,
same as `VW_DEVICE_REUSE_WATCHLIST` and `VW_IP_REUSE_WATCHLIST`. Unlike those two views,
which look at a device or IP from the shared-infrastructure side (how many distinct
accounts used it), this looks from the account's own side -- how many distinct brand-new
devices it has started using -- so it catches an account-takeover pattern neither of those
views would. See DDL in `snowflake/ddl/20_create_new_device_for_account_watchlist.sql`.

`VW_NEW_DEVICE_FOR_ACCOUNT_WATCHLIST` (one row per account):

| Column | Type | Description |
|---|---|---|
| account_id | string | The account being evaluated |
| new_devices_48h | number | Distinct devices this account used for the first time in the trailing 48h |
| last_new_device_ts | timestamp | Timestamp of the most recent first-use transaction |
| new_device_risk_tier | string | `NORMAL`, `ELEVATED` (>=2 new devices), or `HIGH` (>=3 new devices) |

`VW_NEW_DEVICE_FOR_ACCOUNT_TRIAGE_QUEUE` joins `ELEVATED`/`HIGH` accounts back to each
individual first-use device and its first-seen timestamp, sorted by `new_devices_48h` then
first-use time, both descending -- so an analyst goes straight from "this account is
burning through new devices" to "these are the devices and timestamps to pull up" -- see
`docs/runbook.md`'s Daily operation section.

## Snowflake: `MARTS.VW_MERCHANT_CATEGORY_DIVERSITY_WATCHLIST`, `MARTS.VW_MERCHANT_CATEGORY_DIVERSITY_TRIAGE_QUEUE`

Fraud-ops-queryable counterpart to the Databricks `add_merchant_category_diversity_feature`
model feature -- recomputes the same trailing-24h distinct `merchant_category` count directly
off `MARTS.FCT_TRANSACTIONS`, mirroring `VW_CURRENCY_DIVERSITY_WATCHLIST`'s shape and windowing
exactly so the model feature and the fraud-ops watchlist never disagree on what counts as
"recent". Catches an account spreading its spend across many unrelated merchant categories in a
short window -- a classic pattern once a stolen card clears its first test authorization and
gets run through whatever a fraudster can reach next, rather than the handful of categories a
single legitimate cardholder's own routine normally touches in a day. See DDL in
`snowflake/ddl/22_create_merchant_category_diversity_watchlist.sql`.

`VW_MERCHANT_CATEGORY_DIVERSITY_WATCHLIST` (one row per account, filtered to accounts at or
above the `ELEVATED` tier):

| Column | Type | Description |
|---|---|---|
| account_id | string | The account being evaluated |
| distinct_merchant_categories_24h | number | Count of distinct `merchant_category` values this account transacted in over the trailing 24h |
| txn_count_24h | number | Total transaction count for this account over the trailing 24h |
| txn_volume_24h | decimal | Total transaction amount for this account over the trailing 24h |
| last_transaction_ts | timestamp | Timestamp of the account's most recent transaction in the window |
| merchant_categories_seen | array | The distinct merchant categories seen, for quick analyst review |
| merchant_category_diversity_tier | string | `ELEVATED` (>=5 distinct categories) or `HIGH` (>=7 distinct categories) |

`VW_MERCHANT_CATEGORY_DIVERSITY_TRIAGE_QUEUE` is the watchlist filtered to the `HIGH` tier,
sorted by `distinct_merchant_categories_24h` then `txn_volume_24h`, both descending -- see
`docs/runbook.md`'s Daily operation section.

## Snowflake: `MARTS.VW_FIRST_TIME_MERCHANT_WATCHLIST`, `MARTS.VW_FIRST_TIME_MERCHANT_TRIAGE_QUEUE`

Fraud-ops-queryable counterpart to the Databricks `add_first_time_merchant_feature` model
feature -- flags an account transacting with several brand-new merchants in a trailing 24h
window (a stolen card's first wave of real-world testing across unfamiliar merchants, the
missing fraud-ops-side half of that feature's own pairing with `add_amount_deviation_feature`).
Sourced from `MARTS.FCT_TRANSACTIONS` rather than `RAW.RAW_TRANSACTIONS` -- unlike the
device/IP-reuse and new-device-for-account views, `merchant_id` survives into the curated fact
table, so this view can read the cleaned, deduplicated data directly. See DDL in
`snowflake/ddl/23_create_first_time_merchant_watchlist.sql`.

`VW_FIRST_TIME_MERCHANT_WATCHLIST` (one row per account):

| Column | Type | Description |
|---|---|---|
| account_id | string | The account being evaluated |
| new_merchants_24h | number | Distinct merchants this account transacted with for the first time in the trailing 24h |
| new_merchant_volume_24h | decimal | Sum of the amounts of those first-time-merchant transactions |
| last_new_merchant_ts | timestamp | Timestamp of the most recent first-use transaction |
| first_time_merchant_tier | string | `NORMAL`, `ELEVATED` (>=3 new merchants), or `HIGH` (>=4 new merchants) |

`VW_FIRST_TIME_MERCHANT_TRIAGE_QUEUE` joins `ELEVATED`/`HIGH` accounts back to each
individual first-use merchant, its first-seen timestamp, and that transaction's amount,
sorted by `new_merchants_24h` then `new_merchant_volume_24h`, both descending -- so an
analyst goes straight from "this account is sweeping through new merchants" to "these are
the merchants and amounts to pull up" -- see `docs/runbook.md`'s Daily operation section.

## Snowflake: `MARTS.VW_AMOUNT_DEVIATION_WATCHLIST`, `MARTS.VW_AMOUNT_DEVIATION_TRIAGE_QUEUE`

Fraud-ops-queryable counterpart to the Databricks `add_amount_deviation_feature` model
feature -- flags a trailing-24h transaction whose amount is a statistical outlier (>=3.0
standard deviations) against that same account's own trailing 30-day mean/stddev, the
identical threshold and window `add_amount_deviation_feature` uses so the two surfaces
never disagree on what counts as an outlier. Unlike every other watchlist in this schema
(volume, cadence, dormancy, location, currency spread, or round-dollar shape), this is the
only one driven by a single transaction's size relative to that specific account's own
history. See DDL in `snowflake/ddl/21_create_amount_deviation_watchlist.sql`.

`VW_AMOUNT_DEVIATION_WATCHLIST` (one row per flagged transaction):

| Column | Type | Description |
|---|---|---|
| account_id | string | The account being evaluated |
| transaction_id | string | The flagged transaction |
| transaction_ts | timestamp | When the flagged transaction occurred |
| amount | decimal | The flagged transaction's amount |
| merchant_id | string | Merchant on the flagged transaction |
| channel | string | Channel of the flagged transaction |
| amount_mean_30d | decimal | Account's trailing 30-day mean transaction amount |
| amount_stddev_30d | decimal | Account's trailing 30-day transaction amount standard deviation |
| amount_zscore_30d | decimal | How many standard deviations above `amount_mean_30d` this transaction's amount sits |
| deviation_risk_tier | string | `NORMAL`, `ELEVATED` (z-score >=3), or `HIGH` (z-score >=5) |

`VW_AMOUNT_DEVIATION_TRIAGE_QUEUE` is the watchlist filtered to `ELEVATED`/`HIGH`, sorted by
`amount_zscore_30d` descending -- see `docs/runbook.md`'s Daily operation section.
