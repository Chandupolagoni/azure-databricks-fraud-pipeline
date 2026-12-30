# Changelog

All notable changes to this project are documented here. Dates are the week the increment landed.

## [Unreleased]

## 2026-12-28 — First-time-merchant watchlist view

- Added `snowflake/ddl/23_create_first_time_merchant_watchlist.sql`:
  `VW_FIRST_TIME_MERCHANT_WATCHLIST` / `VW_FIRST_TIME_MERCHANT_TRIAGE_QUEUE`, the
  fraud-ops-queryable counterpart to the Databricks `add_first_time_merchant_feature`
  model feature -- flags an account transacting with 3+ brand-new merchants in a trailing
  24h window, the fraud-ops-side half of that feature's own pairing with
  `add_amount_deviation_feature` (a stolen card's first wave of real-world testing across
  unfamiliar merchants, which an amount-outlier flag alone can miss). Sourced from
  `MARTS.FCT_TRANSACTIONS` directly, since `merchant_id` survives into the curated fact
  table unlike `device_id`/`ip_address`
- Updated `docs/data_dictionary.md` and `docs/runbook.md` with the new view's columns, risk
  tiers, and a Daily operation triage bullet

## 2026-12-27 — Merchant category diversity watchlist view

- Added `snowflake/ddl/22_create_merchant_category_diversity_watchlist.sql`:
  `VW_MERCHANT_CATEGORY_DIVERSITY_WATCHLIST` / `VW_MERCHANT_CATEGORY_DIVERSITY_TRIAGE_QUEUE`,
  the fraud-ops-queryable counterpart to the Databricks `add_merchant_category_diversity_feature`
  model feature -- recomputes the same trailing-24h distinct-merchant-category count directly
  off `FCT_TRANSACTIONS`, mirroring `15_create_currency_diversity_watchlist.sql`'s shape and
  windowing so the model feature and the fraud-ops watchlist never disagree on what counts as
  "recent", closing the one gap where a shipped Databricks feature had no MARTS-side watchlist
- Updated `docs/data_dictionary.md` and `docs/runbook.md` with the new view's columns, risk
  tiers, and a Daily operation triage bullet

## 2026-12-27 — Amount-deviation watchlist view

- Added `snowflake/ddl/21_create_amount_deviation_watchlist.sql`:
  `VW_AMOUNT_DEVIATION_WATCHLIST` / `VW_AMOUNT_DEVIATION_TRIAGE_QUEUE`, the
  fraud-ops-queryable counterpart to the Databricks `add_amount_deviation_feature` model
  feature -- flags a trailing-24h transaction whose amount sits 3.0+ standard deviations
  above that account's own trailing 30-day mean, closing the last of the three
  Databricks-only fraud features (amount-deviation, first-time-merchant, night-transaction)
  flagged as having no dedicated Snowflake watchlist
- Updated `docs/data_dictionary.md` and `docs/runbook.md` with the new view's columns, risk
  tiers, and a Daily operation triage bullet

## 2026-12-25 — New-device-for-account watchlist view

- Added `snowflake/ddl/20_create_new_device_for_account_watchlist.sql`:
  `VW_NEW_DEVICE_FOR_ACCOUNT_WATCHLIST` / `VW_NEW_DEVICE_FOR_ACCOUNT_TRIAGE_QUEUE`, the
  fraud-ops-queryable counterpart to the Databricks `add_new_device_for_account_feature`
  model feature -- flags an account transacting from 2+ brand-new devices in a trailing 48h
  window, the account-side mirror of `VW_DEVICE_REUSE_WATCHLIST` (which watches a device for
  multiple accounts instead), closing the one account-takeover gap flagged as a good next
  increment in the previous entry
- Updated `docs/data_dictionary.md` and `docs/runbook.md` with the new view's columns, risk
  tiers, and a Daily operation triage bullet

## 2026-12-25 — Merchant category diversity feature

- Added `add_merchant_category_diversity_feature` to
  `databricks/src/transformations/fraud_features.py`: trailing-24h distinct `merchant_category`
  count per account (`distinct_merchant_categories_24h`) and a flag at or above the new
  `MERCHANT_CATEGORY_DIVERSITY_THRESHOLD` (5) (`is_wide_merchant_category_spread_24h`) -- mirrors
  `add_currency_diversity_feature`'s shape and windowing, but catches a stolen card being run
  across many unrelated merchant categories in a short window (a pattern `add_first_time_merchant_feature`
  only sees one merchant at a time, and `add_currency_diversity_feature` doesn't see at all unless
  the categories also span currencies) once it clears its first test authorization. Wired into
  `build_fraud_feature_set`.
- Added `tests/test_fraud_features.py::test_merchant_category_diversity_flags_wide_spread_in_window`
  and `::test_merchant_category_diversity_does_not_flag_routine_spread` covering the threshold and
  a normal single-cardholder day's category spread.
- Updated `docs/data_dictionary.md`'s Gold feature table with the two new columns.

## 2026-12-22 — Merchant volume-spike watchlist view

- Added `snowflake/ddl/19_create_merchant_volume_spike_watchlist.sql`:
  `VW_MERCHANT_VOLUME_SPIKE_WATCHLIST` (trailing-1h transaction count per merchant compared
  against that merchant's own trailing-7-day average hourly volume) and
  `VW_MERCHANT_VOLUME_SPIKE_TRIAGE_QUEUE` (ELEVATED/HIGH merchants, worst first by spike
  ratio) -- the first watchlist driven by the merchant side rather than a single account's
  behavior, catching a compromised POS terminal or complicit merchant batching through
  stolen cards spread across many different accounts, a pattern none of the account-side
  views (velocity, card-testing, impossible-travel, currency-diversity, round-amount,
  IP/device-reuse) are positioned to catch on their own. Baseline is each merchant's own
  trailing-7-day average rather than a fixed count, so a high-volume and a low-volume
  merchant are each compared against their own normal cadence instead of one flat
  threshold.
- Updated `docs/data_dictionary.md` with both views' column definitions and
  `docs/runbook.md`'s Daily operation section with the merchant volume-spike triage query.

## 2026-12-18 — Device-reuse watchlist view

- Added `snowflake/ddl/18_create_device_reuse_watchlist.sql`: `VW_DEVICE_REUSE_WATCHLIST`
  (per-device rollup of distinct accounts transacting from the same device fingerprint in
  a trailing 24h window) and `VW_DEVICE_REUSE_TRIAGE_QUEUE` (ELEVATED/HIGH devices joined
  back to the individual accounts and transactions that shared them) -- the
  fraud-ops-queryable counterpart to the `add_device_reuse_feature` Databricks model
  feature, which previously had no dedicated watchlist unlike every other
  shared-infrastructure signal (IP-reuse, card-testing). Sourced from
  `RAW.RAW_TRANSACTIONS` rather than `MARTS.FCT_TRANSACTIONS`, since `device_id` does not
  survive into the curated fact table, same as `ip_address`. Risk tiers are set one notch
  lower than the IP-reuse watchlist's (ELEVATED at 2 distinct accounts, HIGH at 4) since a
  device match is a stronger, harder-to-share-innocently signal than an IP match.
- Updated `docs/data_dictionary.md` with both views' column definitions and
  `docs/runbook.md`'s Daily operation section with the device-reuse triage query.

## 2026-12-15 — IP-reuse watchlist view

- Added `snowflake/ddl/17_create_ip_reuse_watchlist.sql`: `VW_IP_REUSE_WATCHLIST` (per-IP
  rollup of distinct accounts transacting from the same address in a trailing 24h window)
  and `VW_IP_REUSE_TRIAGE_QUEUE` (ELEVATED/HIGH IPs joined back to the individual accounts
  and transactions that shared them) -- the fraud-ops-queryable counterpart to the
  `add_ip_reuse_feature` Databricks model feature added 2026-12-14, following the same
  model-feature/Snowflake-watchlist split already used for round-amount structuring and
  card-testing. Sourced from `RAW.RAW_TRANSACTIONS` rather than `MARTS.FCT_TRANSACTIONS`,
  since `ip_address` does not survive into the curated fact table.
- Updated `docs/data_dictionary.md` with both views' column definitions and
  `docs/runbook.md`'s Daily operation section with the IP-reuse triage query.

## 2026-12-14 — IP-reuse fraud feature

- Added `add_ip_reuse_feature` to `databricks/src/transformations/fraud_features.py`:
  distinct accounts transacting from the same `ip_address` in a trailing 24h window
  (`distinct_accounts_per_ip_24h`), mirroring `add_device_reuse_feature`'s windowing
  exactly but partitioned on IP instead of device. `device_id` is only populated for
  channels that actually fingerprint a device (mobile app, a recognized browser) --
  card-present swipes and phone/IVR-channel transactions carry no device fingerprint
  at all, so the existing shared-device signal has blind spots for exactly the channels
  where a fraud ring working several stolen accounts from one NAT'd IP or VPN exit node
  would otherwise go undetected. `ip_address` lands in `RAW_TRANSACTIONS` and survives
  `cleansing.py::apply_data_quality_rules` for every channel, making it a strictly
  wider-coverage fallback for the same shared-infrastructure pattern. Also corrected
  `add_device_reuse_feature`'s docstring, which claimed to cover "device/IP" while only
  ever implementing the device-side partition.
- Documented `distinct_accounts_per_ip_24h` in `docs/data_dictionary.md`.
- Added `tests/test_fraud_features.py::test_ip_reuse_counts_distinct_accounts` and
  `::test_ip_reuse_does_not_flag_single_account_on_its_own_ip` covering the shared-IP
  count and the no-signal single-account case.

## 2026-12-14 — Round-amount structuring watchlist view

- Added `snowflake/ddl/16_create_round_amount_structuring_watchlist.sql`:
  `VW_ROUND_AMOUNT_STRUCTURING_WATCHLIST` flags an account running a trailing 7-day burst
  of round-dollar ($50-multiple, no-cents) transactions -- the fraud-ops-queryable
  counterpart to the Databricks `add_round_amount_feature` model feature, which lands the
  same signal in the Gold feature table for the model but left fraud-ops with no way to
  query it ad hoc, unlike every other behavioral signal (velocity, card-testing, dormancy,
  impossible-travel, currency-diversity), which already has its own MARTS watchlist.
  `VW_ROUND_AMOUNT_STRUCTURING_TRIAGE_QUEUE` filters to `ELEVATED`/`HIGH` risk tiers, sorted
  by `round_amount_count_7d` then `round_amount_rate_7d`.
- Documented both views in `docs/data_dictionary.md` and added a Daily operation bullet in
  `docs/runbook.md`.

## 2026-12-11 — ADLS storage-availability warning alert

- Added `azurerm_monitor_metric_alert.storage_availability_warning` to
  `terraform/modules/monitoring/main.tf`: watches the ADLS storage account's platform
  `Availability` metric (15-minute averaging window) and pages the module's existing
  `data_alerts` action group when it drops below `storage_availability_alert_threshold_percent`
  (default 99%). The module's existing storage-side alert, `storage_capacity_warning`, is a
  slow-moving capacity-planning signal over a 6-hour window; none of the module's alerts
  previously covered the account's own read/write success rate degrading, which every daily
  ingestion job (ADF landing writes, Databricks Bronze/Silver/Gold, Snowpipe's own reads off
  the account) depends on.
- Added the `storage_availability_alert_threshold_percent` variable to both
  `terraform/variables.tf` and `terraform/modules/monitoring/variables.tf`, and wired it
  through `terraform/main.tf`'s `module "monitoring"` block.
- Documented the new alert in `docs/runbook.md`'s Alerting section and added a troubleshooting
  table row.


## 2026-12-11 — Currency-diversity watchlist view

- Added `snowflake/ddl/15_create_currency_diversity_watchlist.sql`:
  `VW_CURRENCY_DIVERSITY_WATCHLIST` flags an account transacting in 3+ distinct currencies
  in the trailing 24h, recomputed directly off `FCT_TRANSACTIONS` -- the fraud-ops-queryable
  counterpart to the Databricks `add_currency_diversity_feature` model feature added
  2026-12-08, which lands the same signal in the Gold feature table for the model but left
  fraud-ops with no way to query it ad hoc, unlike every other behavioral signal (velocity,
  card-testing, dormancy, impossible-travel), which already has its own MARTS watchlist.
  `VW_CURRENCY_DIVERSITY_TRIAGE_QUEUE` filters to the `HIGH` tier (>=5 currencies), sorted by
  `distinct_currencies_24h` then `txn_volume_24h`.
- Documented both views in `docs/data_dictionary.md` and added a Daily operation bullet in
  `docs/runbook.md`.

## 2026-12-08 — Currency-diversity fraud feature

- Added `add_currency_diversity_feature` to `databricks/src/transformations/fraud_features.py`:
  a trailing 24h distinct-currency count per account (`distinct_currencies_24h`) and an
  `is_multi_currency_24h` flag at or above the new `MULTI_CURRENCY_THRESHOLD` (3).
  `add_geo_velocity_feature` already looks at cross-border activity, but only between two
  *consecutive* transactions -- authorizations spread across several currencies in parallel,
  interleaved with the account's own legitimate activity, can dodge that consecutive-pair check
  entirely. This instead counts distinct `currency` values directly over the window, with no
  ordering assumption. Wired into `build_fraud_feature_set` after `add_night_transaction_feature`.
- Documented both new columns in `docs/data_dictionary.md`'s `fraud_features` table.
- Added `tests/test_fraud_features.py::test_currency_diversity_flags_wide_spread_in_window` and
  `::test_currency_diversity_does_not_flag_single_currency_activity` covering the threshold flag
  and the single-currency no-op case.

## 2026-12-06 — Direct unit tests for the trailing-window transaction velocity features

- Added `tests/test_fraud_features.py` coverage for `add_transaction_velocity_features`
  (`txn_count_1h`/`txn_amount_sum_1h`/`txn_count_24h`/`txn_amount_sum_24h`), the first feature
  function in `build_fraud_feature_set`'s pipeline and, until now, the only one in that module
  without direct test coverage -- every downstream feature (geo-velocity, device reuse, amount
  deviation, etc.) already had dedicated tests, but the trailing 1h/24h velocity window logic
  itself was only being exercised indirectly through whichever other tests happened to build a
  `DataFrame` with multiple rows per account
- New cases cover: counting/summing within the trailing 1h window and confirming a transaction
  older than 1h correctly ages out of it, the wider 24h window picking up a transaction the 1h
  window misses, and that the per-account partitioning keeps one account's velocity figures from
  leaking into another account's count/sum on the same window boundary

## 2026-12-05 — ADLS storage-capacity warning alert

- Added `azurerm_monitor_metric_alert.storage_capacity_warning` to `terraform/modules/monitoring/main.tf`:
  watches the ADLS storage account's platform `UsedCapacity` metric (6-hour averaging window, since
  capacity growth from daily batch ingestion is a slow trend, not a spike to catch fast) and pages the
  module's existing `data_alerts` action group when it clears `storage_capacity_alert_threshold_bytes`.
  Unlike the module's existing log-based alerts (mass blob delete, ADF pipeline failure, Databricks job
  failure, Key Vault access denied), which all watch for something going wrong in near-real-time, this is
  a capacity-planning signal that nothing in the module previously covered -- a financial platform
  ingesting daily transaction files indefinitely can otherwise creep toward its account's practical
  ceiling unnoticed until writes start erroring
- Added `storage_capacity_alert_threshold_bytes` to `terraform/modules/monitoring/variables.tf` and
  `terraform/variables.tf` (default 10 TiB), wired through `terraform/main.tf`; overridden to 100 GiB in
  `terraform/environments/dev.tfvars` so the alert is actually exercisable against dev's much smaller
  synthetic data volume instead of sitting unreachable at the prod-scale default
- Documented the new alert in `docs/runbook.md`'s Daily operation section and added a Common incidents row
  for a not-firing alert

## 2026-12-05 — Overnight transaction feature

- Added `add_night_transaction_feature` to `databricks/src/transformations/fraud_features.py`:
  flags transactions whose local hour falls in a configurable overnight window
  (`NIGHT_HOUR_START`/`NIGHT_HOUR_END`, 1am-5am) as `is_night_transaction`, and computes each
  account's trailing 7-day rate of such transactions (`night_transaction_rate_7d`). None of the
  existing features look at *when in the day* a transaction happens -- a single overnight
  transaction is weak on its own (shift workers, travelers, late-night shoppers), but a sudden
  run of several on an account that normally never transacts overnight is a much stronger
  signal, mirroring the trailing-rate approach already used by `add_round_amount_feature`.
  Wired into `build_fraud_feature_set` after `add_round_amount_feature`.
- Documented both new columns in `docs/data_dictionary.md`'s `fraud_features` table.
- Added `tests/test_fraud_features.py::test_night_transaction_flags_overnight_hour` and
  `::test_night_transaction_rate_reflects_trailing_window` covering the hour-bound flag (including
  the inclusive `NIGHT_HOUR_END` boundary) and the trailing-window rate computation.

## 2026-12-04 — New-device-for-account fraud feature

- Added `add_new_device_for_account_feature` to `databricks/src/transformations/fraud_features.py`:
  a per-(account_id, device_id) cumulative count (`account_device_txn_seq`) and
  `is_new_device_for_account` flag, shaped like `add_first_time_merchant_feature` but applied to
  `device_id` instead of `merchant_id`. `add_device_reuse_feature` already looks at a device from
  the device's own perspective (how many distinct accounts share it); this adds the account's
  perspective (has this account ever transacted from this device before), which is the signal
  that actually fires on a straightforward account-takeover from a new device with no sharing
  involved. Rows with a null `device_id` (`card-present`/`card-not-present`/`atm` channels) are
  left unflagged rather than counted as new, and the feature is wired into
  `build_fraud_feature_set`
- Added `tests/test_fraud_features.py` coverage for the first-pairing-flags-true /
  repeat-pairing-flags-false behavior, independent tracking across accounts sharing a device, and
  the null-`device_id` no-op case
- Documented the two new Gold columns in `docs/data_dictionary.md`

## 2026-12-03 — Impossible-travel watchlist

- Added `snowflake/ddl/14_create_impossible_travel_watchlist.sql`: `VW_IMPOSSIBLE_TRAVEL_WATCHLIST`
  flags a transaction whose `country_code` differs from the same account's immediately
  preceding transaction, landing too soon after it (<3h) for plausible travel between the
  two -- a compromised-card signal distinct from the existing velocity, card-testing, and
  dormancy views, none of which look at *where* a transaction came from.
  `VW_IMPOSSIBLE_TRAVEL_TRIAGE_QUEUE` filters to `ELEVATED`/`CRITICAL`, shortest gap first
  then by amount.
- Documented both views in `docs/data_dictionary.md` and added a Daily operation bullet to
  `docs/runbook.md`.

## 2026-12-01 — Round-dollar-amount structuring feature

- Added `add_round_amount_feature` to `databricks/src/transformations/fraud_features.py`:
  flags transactions with a positive, no-cents, multiple-of-50 amount (`is_round_amount`) and
  computes each account's trailing 7-day rate of such amounts (`round_amount_rate_7d`). None of
  the existing features look at the shape of the amount itself --
  `add_amount_deviation_feature` catches amounts unusually large for the account, but a round,
  human- or script-picked dollar figure is a distinct structuring/card-testing signal that can
  hide inside an otherwise ordinary-sized transaction. Wired into `build_fraud_feature_set`.
- Documented both new columns in `docs/data_dictionary.md`'s `fraud_features` table.
- Added `tests/test_fraud_features.py::test_round_amount_flags_round_dollar_values` and
  `::test_round_amount_rate_reflects_trailing_window` covering the flag and the trailing-window
  rate computation.

## 2026-12-01 — Key Vault access-denied spike alert

- Added a new `azurerm_monitor_scheduled_query_rules_alert_v2.key_vault_access_denied` resource
  to `terraform/modules/monitoring/main.tf`, scoped to the same Log Analytics workspace as the
  existing mass-blob-delete/ADF-pipeline-failure/Databricks-job-failure alerts, querying the
  `key_vault` diagnostic setting's `AuditEvent` logs for `ResultType != "Success"` rows. The
  secret access review bullet in `docs/runbook.md`'s Daily operation section only surfaced a
  denied Key Vault call when someone went looking for it in the Log Analytics workspace --
  this pages the shared `data_alerts` action group in near-real-time instead, the same way the
  other three alerts already do for their own resources.
- Unlike `adf_pipeline_failure_alert_threshold`/`databricks_job_failure_alert_threshold`
  (default `0`, first failure pages), the new `key_vault_access_denied_alert_threshold`
  defaults to `5` within a 15-minute window (`key_vault_access_denied_alert_window_minutes`) --
  an occasional denied call (a redeployed app still holding a stale access policy, a typo'd
  secret name) happens during normal operation and shouldn't page on its own, only a
  genuine spike should. Dev loosens this further to `15` to match
  `adf_pipeline_failure_alert_threshold`'s reasoning: dev's shared service principal
  credentials rotate more often and test fixtures occasionally hit a stale policy.
- Wired both new variables through `terraform/variables.tf` and `module "monitoring"` in
  `terraform/main.tf`, matching the existing ADF/Databricks failure-alert variables' pattern.
- Added a Daily operation review bullet and a Common incidents row to `docs/runbook.md`.

## 2026-11-30 — Retry policy on raw-zone copy activity

- Added a `policy` block (`retry: 3`, `retryIntervalInSeconds: 30`, `timeout: 0.12:00:00`) to
  `CopyToRawZone` in `adf/pipelines/pl_ingest_raw_transactions.json`. `ForEachSourceFile` runs
  up to 8 of these copies concurrently (`batchCount: 8`), and previously any one of them
  hitting a transient blob-storage or network blip failed that iteration -- and therefore the
  whole `ForEachSourceFile` activity, since it isn't configured to continue past a failed
  item -- with no retry before `LogIngestionAudit` was skipped and the pipeline run failed.
  `LookupSourceFileManifest` is left without a retry policy for now: it's a single read of one
  known-small manifest file, not a per-file fan-out, so a genuine failure there is more likely
  to mean the manifest itself is missing or malformed (see `docs/runbook.md`'s
  `ForEachSourceFile` runs zero iterations incident) than a transient blip worth retrying.

## 2026-11-30 — Databricks job-failure alert

- Added a `jobs` `enabled_log` category to the existing `databricks_workspace` diagnostic
  setting in `terraform/modules/monitoring/main.tf`, and a new
  `azurerm_monitor_scheduled_query_rules_alert_v2.databricks_job_failure` resource that pages
  the shared `data_alerts` action group on failed Databricks job runs. The ADF
  pipeline-failure alert already covers a failed `pl_ingest_raw_transactions`/
  `pl_orchestrate_full_pipeline` run, but neither it nor the existing workspace-level audit
  logs said anything about `job_config.json`'s Bronze/Silver/Gold job or
  `drift_monitor_job_config.json` itself failing -- this closes that gap, the compute-side
  counterpart to the ADF alert.
- Added `databricks_job_failure_alert_threshold` (default `0`, first failure pages) and
  `databricks_job_failure_alert_window_minutes` (default `15`) to
  `terraform/modules/monitoring/variables.tf` and `terraform/variables.tf`, and wired both
  through `module "monitoring"` in `terraform/main.tf`.
- Added a Daily operation review bullet and a Common incidents row to `docs/runbook.md`.

## 2026-11-30 — Dormant-account reactivation watchlist view

- Added `snowflake/ddl/13_create_dormant_account_reactivation_view.sql`:
  `MARTS.VW_DORMANT_ACCOUNT_REACTIVATION_WATCHLIST` flags a transaction that landed after a
  long silent gap on that account (`dormant_days >= 60`, reactivation within the trailing 7
  days), tiered `ELEVATED`/`HIGH` at 60/180 days dormant. Unlike the existing velocity
  (`VW_ACCOUNT_VELOCITY_WATCHLIST`) and card-testing (`VW_CARD_TESTING_WATCHLIST`) views,
  which both look for unusual activity *within* a trailing window, this looks at the gap
  *since* the account's previous transaction -- a dormant-or-forgotten account suddenly
  transacting again is a common account-takeover pattern that a window-based view has no
  prior activity to compare against and so can't catch.
  `VW_DORMANT_ACCOUNT_REACTIVATION_TRIAGE_QUEUE` filters to `ELEVATED`/`HIGH`, sorted by
  `dormant_days` then `reactivation_amount`.
- Documented both views in `docs/data_dictionary.md`; added a Daily operation review bullet
  and a Common incidents row to `docs/runbook.md`.

## 2026-11-30 — First-time account/merchant fraud feature

- Added `add_first_time_merchant_feature` to `databricks/src/transformations/fraud_features.py`:
  flags a transaction as the account's first-ever transaction with that merchant
  (`is_first_time_merchant`), via a per-`(account_id, merchant_id)` cumulative transaction
  count (`account_merchant_txn_seq`). A stolen card's first real test tends to land on a
  merchant the account has never used before, and at an amount that may not clear
  `add_amount_deviation_feature`'s `OUTLIER_ZSCORE_THRESHOLD` on its own -- this gives the
  model a feature to combine with the amount-deviation signal instead of relying on it alone.
  Wired into `build_fraud_feature_set` after `add_amount_deviation_feature`.
- Added `tests/test_fraud_features.py` coverage for the first-time-per-merchant flag flipping
  back to `True` on a new merchant, and for independent per-account tracking of the same
  merchant.
- Documented `is_first_time_merchant`/`account_merchant_txn_seq` in `docs/data_dictionary.md`'s
  Gold feature table.

## 2026-11-30 — Card-testing burst detection view

- Added `snowflake/ddl/12_create_card_testing_watchlist.sql`: `MARTS.VW_CARD_TESTING_WATCHLIST`
  flags accounts with a cluster of low-dollar (`<= $2.00`) transactions across multiple
  merchants within a trailing 1-hour window -- the short-window, low-dollar counterpart to
  `VW_ACCOUNT_VELOCITY_WATCHLIST`'s 7-day flagged-rate view. A card-testing attack (a stolen
  card run through a string of tiny authorizations to confirm it's still live before a large
  purchase) plays out in minutes and rarely trips `fraud_features.py`'s
  `OUTLIER_ZSCORE_THRESHOLD`, which is tuned for unusually *large* transactions, not unusually
  *many small* ones -- so the existing 7-day account view is both too slow and tuned for the
  wrong signal to catch it. `VW_CARD_TESTING_TRIAGE_QUEUE` filters to `ELEVATED`/`HIGH`,
  sorted by distinct merchant spread then transaction count.
- Documented both views in `docs/data_dictionary.md`; added a Daily operation review bullet
  and a Common incidents row (thresholds not clearing on a known stolen-card report) to
  `docs/runbook.md`

## 2026-11-20 — Wire the amount-deviation outlier flag into the trained feature set

- Added `is_amount_outlier` to `ml/src/feature_store.py::FEATURE_COLUMNS` and to
  `make_synthetic_training_frame`'s generated schema (folded into the synthetic
  fraud-score weighting alongside the other risk signals)
- `add_amount_deviation_feature` (`databricks/src/transformations/fraud_features.py`,
  2026-11-11) started computing `is_amount_outlier` and `build_fraud_feature_set` wired
  it into the Gold `fraud_features` table, but `FEATURE_COLUMNS` — the single list
  `train.py`, `inference.py::score_batch`, and `serving.py::build_scoring_payload` all
  select columns from — was never updated at the same time. The column existed all the
  way through the pipeline but was silently dropped before it ever reached the model:
  training never saw it, batch scoring never saw it, and the real-time serving endpoint
  would have rejected it as an unrecognized feature. This closes that gap so the feature
  the 2026-11-11 change actually computes is the one the model actually trains and scores on.
- Added `tests/test_feature_store.py::test_feature_columns_includes_amount_deviation_outlier_flag`
  as a regression test against the same class of gap recurring for a future feature
- Documented `is_amount_outlier` in `docs/data_dictionary.md`'s Gold feature table
  (it was added to the Snowflake `RAW_FRAUD_FEATURES` row on 2026-11-11 but missed here)
  and in `ml/models/model_card.md`'s feature summary

## 2026-11-11 — Per-account amount-deviation fraud feature

- Added `add_amount_deviation_feature` to `databricks/src/transformations/fraud_features.py`:
  computes a trailing 30-day per-account mean/stddev of transaction `amount` and flags a
  transaction as `is_amount_outlier` when it's more than `OUTLIER_ZSCORE_THRESHOLD` (3.0)
  standard deviations above that account's own history. The existing velocity features
  (`txn_count_*`, `txn_amount_sum_*`) catch unusually *many* or unusually *large-in-aggregate*
  transactions over a window, but miss a single transaction that's simply out of character in
  size for that specific account's normal spending — one large purchase barely moves a 24h sum.
  Wired into `build_fraud_feature_set` alongside the other per-transaction features.
- Added `is_amount_outlier BOOLEAN` to `RAW_FRAUD_FEATURES` in
  `snowflake/ddl/02_create_raw_tables.sql`, alongside the other boolean feature flags already
  landed there (`is_impossible_travel`).
- Added `tests/test_fraud_features.py` coverage for the outlier case and for an account's
  first-ever transaction (undefined stddev, left unflagged rather than treated as an outlier
  by default).

## 2026-10-29 — Task failure monitor view for the warehouse-side task graph

- Added `snowflake/ddl/11_create_task_failure_monitor_view.sql`:
  `MARTS.VW_TASK_FAILURE_MONITOR` surfaces any failed run of `TASK_REFRESH_MARTS`,
  `TASK_REFRESH_FRAUD_SCORES`, or `TASK_RECONCILE_FRAUD_OUTCOMES` in the trailing 7 days,
  pulled from `SNOWFLAKE.ACCOUNT_USAGE.TASK_HISTORY`; `VW_TASK_FAILURE_CASCADE_CHECK` flags
  the case where `TASK_REFRESH_MARTS` failed and `TASK_REFRESH_FRAUD_SCORES` consequently
  never ran at all (its `AFTER` dependency was never satisfied, so it leaves no failed row
  of its own)
- A failed task currently only shows up indirectly, e.g. as `CONFIRMED_FRAUD_OUTCOMES` not
  growing or `VW_ACCOUNT_VELOCITY_TRIAGE_QUEUE` going thin (see `docs/runbook.md`'s Common
  incidents table) — this gives on-call a direct view of the failure itself, mirroring the
  `adf_pipeline_failure` log-based alert one layer down the stack for the warehouse side of
  the pipeline instead of the orchestration side
- Documented both views in `docs/data_dictionary.md`; added the bootstrap step, a Daily
  operation task-failure-review bullet, and a Common incidents row to `docs/runbook.md`

## 2026-10-28 — Direct unit tests for the serving endpoint's readiness poll and scoring call

- Added `tests/test_serving.py::test_wait_until_ready_returns_status_once_ready`,
  `test_wait_until_ready_polls_until_ready`, and
  `test_wait_until_ready_raises_timeout_error_when_never_ready`, covering
  `ml/src/serving.py::wait_until_ready` with a mocked `WorkspaceClient` and
  `monkeypatch`-ed `time.sleep` so the poll loop and timeout path run instantly instead of
  a real multi-second wait
- Added `test_score_transaction_flags_when_prediction_above_threshold`,
  `test_score_transaction_not_flagged_when_prediction_below_threshold`, and
  `test_score_transaction_raises_on_missing_feature`, covering
  `score_transaction` — the low-latency real-time scoring call deploy scripts invoke right
  after `wait_until_ready` confirms the endpoint is live
- Neither function had direct coverage before this: `test_serving.py` exercised
  `build_endpoint_config` and `deploy_serving_endpoint` but stopped short of the two
  functions a deploy actually calls after creating/updating the endpoint, including the
  timeout branch that's easy to get wrong (an off-by-one on the deadline check, or a
  missed `poll_seconds` sleep) and only shows up against a slow real endpoint otherwise

## 2026-10-28 — Malformed-record quarantine for streaming card-auth ingestion

- Added `RESCUED_DATA_COLUMN`/`rescuedDataColumn` wiring to
  `databricks/src/utils/streaming_io.py::read_card_auth_stream`, and a new
  `split_streaming_quality` helper that partitions the stream into (clean, quarantined)
  on that column; added `write_quarantine_stream`, a second append-only sink for the
  quarantined side with its own Delta path/checkpoint. Wired both into
  `databricks/notebooks/05_streaming_card_auth_ingestion.py`
- `card_auth_stream_schema` is pinned explicitly for the reasons noted in its docstring,
  but a pinned schema with no `rescuedDataColumn` means a record Auto Loader can't fully
  coerce into it — a source-side field addition, or a type mismatch like `amount`
  arriving as a string — was previously either dropped or landed in Bronze with the
  mismatched column silently null, indistinguishable from a legitimately missing value.
  This gives the streaming path the same quarantine-by-flag-not-drop behavior the batch
  Silver path already has (`cleansing.py`, `transactions_quarantine`), so a schema
  mismatch is visible and diagnosable instead of silent
- Added `test_split_streaming_quality_separates_rescued_rows` and
  `test_split_streaming_quality_all_clean_when_nothing_rescued` to `tests/test_streaming_io.py`
- Added a Common incidents row to `docs/runbook.md` pointing on-call at the new
  quarantine path's `_rescued_data` column to diagnose a streaming schema mismatch

## 2026-10-28 — Chargeback reconciliation aging/backlog view

- Added `snowflake/ddl/10_create_chargeback_reconciliation_lag_view.sql`:
  `MARTS.VW_CHARGEBACK_RECONCILIATION_AGING` ages every still-open row in
  `RAW.RAW_CHARGEBACK_OUTCOMES` against the T+30 to T+90 day resolution window the feed's
  own DDL comments note, and flags rows where the disputed `transaction_id` has no match
  yet in `FCT_TRANSACTIONS`; `VW_CHARGEBACK_RECONCILIATION_SLA_BREACH_QUEUE` is the
  filtered, oldest-first triage queue, following the same `_SUMMARY`/`_TRIAGE_QUEUE`
  split as `VW_MERCHANT_RISK_SUMMARY`/`VW_MERCHANT_RISK_TRIAGE_QUEUE`
- `SP_RECONCILE_FRAUD_OUTCOMES` only ever produces a row once a dispute is resolved, so
  there was no visibility into the open backlog at all — a dispute silently aging past its
  expected resolution window, or stuck because its transaction hasn't been ingested yet
  (a case the procedure's own join can never close by itself, since it just skips those
  rows every run), looked identical to one still normally in flight with the issuer. This
  view tells those two cases apart so on-call chases the right pipeline
- Documented both views in `docs/data_dictionary.md`; added the bootstrap step and a Daily
  operation chargeback-backlog-review bullet to `docs/runbook.md`, alongside the existing
  chargeback-reconciliation entry

## 2026-10-28 — Log-based alert on failed ADF pipeline runs

- Added `azurerm_monitor_scheduled_query_rules_alert_v2.adf_pipeline_failure` to
  `terraform/modules/monitoring`, following the same pattern as `mass_blob_delete`: it
  queries the `PipelineRuns` diagnostic logs already flowing into the shared Log
  Analytics workspace (2026-10-27) and fires the existing `data_alerts` action group when
  failed pipeline runs exceed a threshold within an evaluation window
- The ADF diagnostic setting added yesterday only makes a failed `pl_ingest_raw_transactions`
  or `pl_orchestrate_full_pipeline` run queryable *after* someone goes looking for it —
  for a once-a-day pipeline that can mean a full day's lag before anyone notices a
  failure. Unlike the mass-delete alert, a failed pipeline run is never expected in
  normal operation, so the threshold defaults to 0 (first failure pages); dev loosens it
  to 3 via `adf_pipeline_failure_alert_threshold` to tolerate intentional failure-path
  testing (bad manifest fixtures, forced linked-service errors) without paging on every
  test run
- Added `adf_pipeline_failure_alert_threshold` and `adf_pipeline_failure_alert_window_minutes`
  variables to `terraform/modules/monitoring` and the root module, wired through
  `terraform/main.tf`; added the `adf_pipeline_failure_alert_id` output
- Updated `architecture.md`'s Ingestion section and `docs/runbook.md`'s Daily operation
  bullet and Common incidents table with the new alert, alongside the existing
  mass-blob-delete entries

## 2026-10-27 — Data Factory pipeline/activity/trigger-run audit logs into the shared Log Analytics workspace

- Added an `azurerm_monitor_diagnostic_setting` for the Data Factory to
  `terraform/modules/monitoring/main.tf` (`data_factory`, `ActivityRuns`/`PipelineRuns`/`TriggerRuns`
  log categories), sending ADF's pipeline-run audit trail into the same
  `azurerm_log_analytics_workspace` the ADLS storage account's blob logs (2026-10-14 predecessor),
  the Databricks workspace's compute-plane logs, and the Key Vault's secret-access logs
  (2026-10-26) already flow into
- `pl_ingest_raw_transactions` and `pl_orchestrate_full_pipeline` both resolve their
  Snowflake/landing credentials out of this same Key Vault at runtime via ADF linked
  services — until now there was no way to tie a specific pipeline run back to the secret
  reads it triggered, or forward to the Databricks job it then invoked; this closes that
  gap, so the ingestion-through-compute audit chain (ADF → Key Vault → Databricks →
  storage) is fully queryable from one Log Analytics workspace
- Added the `data_factory_id` variable to `terraform/modules/monitoring` and wired
  `module.adf.data_factory_id` into it from `terraform/main.tf` — the same forward-reference
  pattern already used for `databricks_workspace_id` and `key_vault_id`, since `module "adf"`
  is declared after `module "monitoring"` in that file
- Added the `adf_audit_diagnostic_setting_id` output
- Updated `architecture.md`'s Ingestion section with a bullet describing the new trail
  alongside the storage/Databricks/Key Vault ones it completes, and `docs/runbook.md`'s
  audit-logging verification step, Daily operation audit-log-review bullet, and Common
  incidents table with the Data Factory equivalents of the existing diagnostic-setting
  entries

## 2026-10-26 — Key Vault secret-access audit logs into the shared Log Analytics workspace

- Added an `azurerm_monitor_diagnostic_setting` for the Key Vault to
  `terraform/modules/monitoring/main.tf` (`key_vault`, `AuditEvent` log category plus
  `AllMetrics`), sending secret-access events into the same `azurerm_log_analytics_workspace`
  the ADLS storage account's blob logs and the Databricks workspace's compute-plane logs
  already flow into (2026-10-14), instead of standing up a third workspace
- Every Snowflake/ADLS credential the platform's Databricks jobs and ADF linked services
  resolve at runtime comes through this Key Vault (`fraud-platform-kv-scope`,
  `modules/key-vault`) — until now, who read or wrote which secret and when wasn't
  queryable anywhere, which is exactly the kind of gap financial-services audit
  requirements flag: the data-plane and compute-plane trails already existed, but the
  credentials backing both of them had no trail of their own
- Added the `key_vault_id` variable to `terraform/modules/monitoring` and wired
  `module.key_vault.key_vault_id` into it from `terraform/main.tf` — another forward
  reference, same pattern as `databricks_workspace_id`'s, since `module "key_vault"` is
  declared after `module "monitoring"` in that file
- Added the `key_vault_audit_diagnostic_setting_id` output
- Updated `architecture.md`'s Storage section with a bullet tying the new secrets-plane
  trail to the existing data-plane/compute-plane ones, and `docs/runbook.md`'s audit-logging
  verification step, Daily operation audit-log-review bullet, and Common incidents table
  with the Key Vault equivalents of the existing storage-diagnostic entries

## 2026-10-22 — Daily model precision/recall trend view

- Added `snowflake/ddl/09_create_model_confusion_matrix_view.sql`: `MARTS.VW_DAILY_MODEL_CONFUSION_MATRIX`
  computes true/false positive/negative counts and precision, recall, and false-positive-rate per
  day and model version off the same `VW_RECONCILED_SCORED_TRANSACTIONS` population
  `ml/src/monitor_drift.py`'s live AUC-PR check already scores against; `VW_MODEL_PRECISION_RECALL_TREND_30D`
  is the trailing-30-day, most-recent-first sibling view for day-to-day review, following the same
  pattern as `VW_MERCHANT_RISK_TRIAGE_QUEUE` / `VW_ACCOUNT_VELOCITY_TRIAGE_QUEUE`
- The drift monitor only surfaces a single rolled-up AUC-PR number, and only on alert; this gives
  fraud-ops and the model owner a browsable day-by-day breakdown of precision vs. recall vs.
  false-positive-rate, so a metric move can be diagnosed (precision down vs. recall down point at
  different root causes) without pulling job logs or re-running a notebook
- Documented both views in `docs/data_dictionary.md`; added the Daily operation runbook entry and
  backfilled the missing `08_create_account_velocity_watchlist.sql` + new `09_...` steps into the
  Snowflake bootstrap sequence in `docs/runbook.md`

## 2026-10-21 — Log-based alert on anomalous mass blob deletes

- Added `azurerm_monitor_action_group.data_alerts` and
  `azurerm_monitor_scheduled_query_rules_alert_v2.mass_blob_delete` to
  `terraform/modules/monitoring`: a log-based alert that queries the `StorageDelete`
  diagnostic logs already flowing into the shared Log Analytics workspace (added for
  `StorageRead`/`StorageWrite`/`StorageDelete` auditing in the 2026-10-14 increment) and
  fires an email notification via the new action group when successful deletes exceed a
  threshold within an evaluation window
- The diagnostic setting alone only makes delete activity queryable *after the fact* —
  an investigator reviewing it once a raw/curated zone has already been wiped by an
  accidental bulk delete or a compromised credential/job is too slow to matter; this
  closes that gap with a near-real-time alert instead
- New variables `mass_delete_alert_threshold` (default 50), `mass_delete_alert_window_minutes`
  (default 5), and `alert_notification_emails` (default `[]`, intentionally left for
  deploy-time injection rather than committed) on `modules/monitoring`, threaded through
  `terraform/variables.tf` and `terraform/main.tf`'s `module "monitoring"` block
- `dev.tfvars` sets the threshold to 200 (synthetic-data refresh and test-fixture teardown
  routinely bulk-delete there) and `prod.tfvars` to 20 (no legitimate prod job bulk-deletes
  raw/curated data, so a tighter threshold catches a real incident faster)
- Updated `architecture.md`'s Storage section with a bullet describing the new alert
  alongside the audit-log bullets it builds on

## 2026-10-16 — Direct unit tests for the ADLS path-building helpers

- Added `tests/test_adls_io.py`: the first direct tests for `databricks/src/utils/adls_io.py`'s
  `MedallionPaths` (`raw`/`silver`/`gold`/`checkpoint` all resolve to the correct container and
  prefix, the `raw_container`/`curated_container`/`checkpoints_container` overrides are honored,
  silver and gold paths never collide for the same table name, and the dataclass is frozen) and
  `databricks/src/utils/spark_session.py`'s `adls_path` helper (bare container URI vs. with a
  sub-path, and that it agrees with `MedallionPaths.raw` for equivalent inputs)
- Both helpers are called from every notebook and transformation module that touches ADLS
  (`01_bronze_ingestion.py` through `06_streaming_fraud_velocity_features.py`, plus
  `streaming_io.py`'s checkpoint wiring), but neither had a test asserting the actual string
  shape of the `abfss://` URIs they build — a typo in a container name or path prefix would
  only have surfaced at job runtime against a real ADLS account, not in CI
- Extends the direct-unit-test sweep (`train.py`, `inference.py`, `feature_store.py`,
  `serving.py`, `monitor_drift.py`, `data_quality_monitor.py`) from the `ml/`/transformation
  layer down into the shared `databricks/src/utils` helpers those modules all build on

## 2026-10-14 — Databricks workspace audit logs into the shared Log Analytics workspace

- Added an `azurerm_monitor_diagnostic_setting` for the Databricks workspace to
  `terraform/modules/monitoring/main.tf` (`databricks_workspace`), sending `accounts`,
  `clusters`, `notebook`, `secrets`, and `workspace` category logs into the same
  `azurerm_log_analytics_workspace` the ADLS storage account's blob audit logs already
  flow into, rather than standing up a second workspace — this is exactly the follow-on
  the module's original header comment called out ("so other resources can send
  diagnostics to the same shared workspace later without duplicating the workspace
  resource")
- Added the `databricks_workspace_id` variable to `terraform/modules/monitoring` and wired
  `module.databricks.workspace_id` into it from `terraform/main.tf` (a forward reference to
  `module "databricks"`, declared later in the same file — Terraform resolves module
  dependencies from references, not declaration order)
- Updated `architecture.md`'s Storage section with a bullet covering the new
  compute-plane audit trail (notebook/cluster/secret-scope activity) alongside the
  existing data-plane one (blob read/write/delete), both landing in one Log Analytics
  workspace
- No new resource IDs are hardcoded: `databricks_workspace_id` only ever arrives as a
  module output, matching how `storage_account_id` was already wired in

## 2026-10-13 — Fix pl_ingest_raw_transactions: missing manifest dataset and broken parameter wiring

- Added `adf/datasets/ds_landing_manifest.json`: the JSON manifest dataset that
  `pl_ingest_raw_transactions`'s `LookupSourceFileManifest` activity has referenced by name
  since the initial release, but which was never actually committed — every deploy of this
  pipeline via the ADF Publish workflow would have failed to validate (or failed at runtime
  the first time it tried to resolve `ds_landing_manifest`) with "dataset not found"
- Fixed two more latent bugs in `pl_ingest_raw_transactions.json` surfaced while diagnosing
  the above: `LookupSourceFileManifest` was missing `"firstRowOnly": false`, so it would
  have returned a single row object under `.output.value` instead of the array
  `ForEachSourceFile`'s `items` expression expects to iterate; and `CopyToRawZone`'s
  `ds_adls_raw_zone` output dataset reference wasn't passing the `sourceSystem` parameter
  that dataset declares and needs to resolve its `raw/<sourceSystem>/<date>` `folderPath`
  expression, so every file would have landed with an unresolved/empty partition path
  instead of the one implied by the manifest entry it came from
- Updated `docs/runbook.md`'s ADF deployment step with the manifest file's expected path,
  shape, and who owns writing it (the upstream landing export job, ahead of the daily
  trigger), and added a Common incidents row for a silently-empty `ForEachSourceFile` run
  caused by a missing or stale manifest, as distinct from the existing schema-drift row

## 2026-10-10 — Direct unit tests for the training module

- Added `tests/test_train.py`: the first direct tests for `ml/src/train.py`, covering
  the `PROMOTION_AUC_PR_THRESHOLD` gate on both sides (`>=`, not `>`, so an `auc_pr`
  exactly at the threshold still promotes), that a clearing run calls
  `MlflowClient.transition_model_version_stage` with the model's latest `None`-stage
  version and `stage="Staging"`, that a non-clearing run never calls it, that the GBM
  hyperparameters and metrics dict are logged via `mlflow.log_params`/`log_metrics`
  exactly as constructed, that the fitted model is registered under `MODEL_NAME` via
  `mlflow.sklearn.log_model`, and that `--synthetic` vs. `--delta-path`/`--labels-path`
  selects `make_synthetic_training_frame` vs. `load_training_frame` correctly
- Following `test_inference.py`'s pattern, the tests patch the whole `train.mlflow`
  module reference rather than `mlflow.sklearn.log_model`/`mlflow.tracking.MlflowClient`
  directly, since `mlflow.sklearn` is a lazy-loading proxy that re-resolves on each
  attribute access and doesn't reliably stay patched across the call inside `train()`;
  `GradientBoostingClassifier` is likewise stubbed so the suite doesn't pay for a real
  `fit()` on every run
- Closes the last gap in the ml/src direct-test sweep: `evaluate.py`, `feature_store.py`,
  `inference.py`, `serving.py`, and `monitor_drift.py` all already had direct tests;
  `train.py` — the module that ties all of them together via the promotion gate — did not

## 2026-10-09 — Direct unit tests for the batch inference module

- Added `tests/test_inference.py`: the first direct tests for `ml/src/inference.py`,
  covering `score_batch`'s model-stage URI (`models:/fraud-risk-classifier/<stage>`,
  defaulting to `Production`), that it reads the fraud-probability column (index 1,
  not 0) out of `predict_proba`, the `is_flagged` threshold boundary at
  `FLAG_THRESHOLD`, that only `FEATURE_COLUMNS` (not incidental extra columns) are
  passed into the model, and that `transaction_id` order and output column shape are
  preserved; plus `write_scores_to_snowflake`'s `MARTS.FRAUD_RISK_SCORES` write (mocked
  `snowflake.connector`, no live warehouse required)
- `mlflow.sklearn` resolves through an internal lazy-loading proxy that re-imports on
  each attribute access, so patching `mlflow.sklearn.load_model` directly doesn't
  reliably stick across the call inside `score_batch`; the tests instead patch the
  whole `inference.mlflow` module reference, which is stable
- Closes the gap where `train.py`, `evaluate.py`, `feature_store.py`, `serving.py`, and
  `monitor_drift.py` all now have direct tests but the batch-scoring path they feed
  into did not

## 2026-10-08 — Direct unit tests for the feature store module

- Added `tests/test_feature_store.py`: the first direct tests for `ml/src/feature_store.py`,
  covering `make_synthetic_training_frame`'s row count/schema, binary label values, that the
  ~3% fraud rate implied by the 97th-percentile threshold holds across sample sizes, determinism
  for a fixed seed, variation across seeds, and unique `transaction_id`s, plus
  `load_training_frame`'s inner-join semantics (mocked `deltalake.DeltaTable`, no live
  ADLS/Delta access required) — both the happy-path join down to the shared `transaction_id`s
  (dropping unmatched rows on either side and only the label column from the labels table) and
  the no-overlap case returning an empty frame
- Closes the gap where `train.py` and `inference.py` both depend on `feature_store.py`'s
  synthetic-data shape and join behavior staying stable, but nothing verified that contract
  automatically, unlike the synthetic data generator and `evaluate_predictions` tests added
  previously

## 2026-10-06 — Account-level velocity watchlist for fraud-ops

- Added `snowflake/ddl/08_create_account_velocity_watchlist.sql`: `VW_ACCOUNT_VELOCITY_WATCHLIST`
  joins the static, offline-recomputed `DIM_CUSTOMER.risk_segment` against a rolling
  trailing-7-day flagged rate and transaction velocity from `FCT_TRANSACTIONS`/`FRAUD_RISK_SCORES`
  — the account-side counterpart to `VW_MERCHANT_RISK_SUMMARY` (06_create_merchant_risk_view.sql),
  which only ever covered the merchant side. A shorter 7-day window is used here than the
  merchant view's 30-day one since account-level fraud bursts play out over days, not weeks.
  `VW_ACCOUNT_VELOCITY_TRIAGE_QUEUE` filters to `ELEVATED`/`HIGH` `velocity_tier`, sorted
  worst-first with `distinct_merchants_7d` as a tiebreaker so a card-testing-style account
  hitting many merchants in the window surfaces ahead of one concentrated at a single merchant
- Updated `docs/data_dictionary.md` with the new view's columns
- Updated `docs/runbook.md`'s Daily operation section with a "fraud-ops account review" note
  mirroring the existing merchant triage queue note, and added a Common incidents row for a
  thin/empty triage queue caused by `TASK_REFRESH_FRAUD_SCORES` lag rather than low volume

## 2026-09-30 — Silver quarantine-rate monitor now fails the job instead of only printing counts

- Added `databricks/src/transformations/data_quality_monitor.py`: `compute_quarantine_rate`
  and `check_quarantine_rate_threshold` turn the `passed`/`quarantined` row counts
  `02_silver_transformations.py` already printed into a real signal — flags once the
  quarantine rate clears `QUARANTINE_RATE_THRESHOLD` (2%) on a batch of at least
  `MIN_ROWS_FOR_CHECK` (100) rows, skipping thin batches the same way
  `monitor_drift.py::MIN_RECONCILED_SAMPLES` skips thin reconciliation windows; a new
  `DataQualityAlertError` + `raise_if_quarantine_rate_breached` fails the run with a
  formatted alert body (`build_dq_alert_message`) so the `silver_transformations` task
  exits non-zero and trips `job_config.json`'s existing `email_notifications.on_failure`
  channel, instead of a bad batch only ever showing up as a line in the job's logs
- Wired the check into `02_silver_transformations.py` right after the existing
  passed/quarantined count printout, and before the quarantine table write
- Added `tests/test_data_quality_monitor.py` covering the rate calculation (including the
  empty-batch zero-division guard), the threshold check's breach/no-breach branches, the
  thin-batch skip even when the rate itself is high, the alert message contents, and both
  branches of `raise_if_quarantine_rate_breached`
- Added a `Common incidents` row to `docs/runbook.md` for the new `DataQualityAlertError`
  failure mode, pointing on-call at `transactions_quarantine` to find the failing rule(s)

## 2026-09-29 — Blob-service audit logging for the ADLS storage account

- Added `terraform/modules/monitoring`: a `azurerm_log_analytics_workspace` plus an
  `azurerm_monitor_diagnostic_setting` on the ADLS storage account's `blobServices/default`,
  shipping `StorageRead`/`StorageWrite`/`StorageDelete` logs and `Transaction` metrics —
  closes a gap where `architecture.md`'s Storage section described firewall/private-endpoint
  access *restrictions* but nothing produced a queryable audit trail of what was actually
  read, written, or deleted, which financial-services data handling requires alongside
  access control
- Wired the new module into `terraform/main.tf` (`module.monitoring`, fed
  `module.storage.storage_account_id`), added `log_analytics_retention_days` to
  `terraform/variables.tf` (default 90) and a `log_analytics_workspace_id` output to
  `terraform/outputs.tf`
- Set environment-specific retention in `dev.tfvars` (30 days — dev doesn't need a long
  audit trail) and `prod.tfvars` (365 days — matches the raw zone's financial-services
  data-handling requirements already reflected in the lifecycle policy)
- Updated `architecture/architecture.md`'s Storage section, IaC section, and design
  decisions, and `docs/runbook.md` with a deployment verification step, a Daily operation
  note on querying `StorageBlobLogs`, and a Common incidents row for a missing diagnostic
  setting


## 2026-09-28 — Direct unit tests for the synthetic data generator

- Added `tests/test_generate_synthetic_data.py`: the first direct tests for
  `scripts/generate_synthetic_data.py`, covering the raw transaction schema shape (field
  order, card-number format, positive amounts, `acct_`/`dev_` id prefixes), that a given
  `--seed` reproduces every field except `transaction_id` (a fresh `uuid4` on each call, by
  design, so it's excluded from the determinism check rather than left to fail intermittently),
  that different seeds vary the generated account sequence, that each `merchant_id` keeps a
  single stable `merchant_category` across the run, that the returned category list has no
  duplicates and matches what the rows actually used, and that `write_csv` creates missing
  parent directories and round-trips row count and content correctly
- Closes the gap where the Free Edition practice path
  (`docs/free_edition_practice.md`) depended on this script's output matching the raw
  transaction schema, but nothing verified that contract automatically

## 2026-09-27 — ADLS lifecycle management policy for raw zone and checkpoints

- Added `azurerm_storage_management_policy` to `terraform/modules/storage/main.tf`: tiers
  `raw/` zone blobs Hot → Cool (`raw_zone_cool_tier_after_days`, default 30) → Archive
  (`raw_zone_archive_after_days`, default 90) as they age past the initial Bronze ingestion
  window instead of paying Hot-tier rates indefinitely for immutable, rarely-read historical
  data, and deletes stale `checkpoints/` blobs outright (`checkpoints_delete_after_days`,
  default 14) since Structured Streaming checkpoints are transient operational state with no
  business retention requirement; `curated/` (Silver + Gold) is intentionally left off the
  policy since it's actively queried by Databricks jobs, Snowflake external tables, and
  ad-hoc analysis
- Wired the three new variables through `terraform/variables.tf` and `terraform/main.tf`,
  and set environment-specific values in `dev.tfvars` (14/30/7 days — dev data churns fast
  and isn't retained for compliance) and `prod.tfvars` (30/90/14 days — matches the raw
  zone's financial-services data-handling requirements)
- Added `lifecycle_management_policy_id` output to the storage module
- Updated `architecture/architecture.md`'s Storage section and `docs/runbook.md` (a Daily
  operation note plus a Common incidents row for finding raw-zone files already tiered down)

## 2026-09-26 — Input validation and direct unit tests for evaluate_predictions

- Hardened `ml/src/evaluate.py::evaluate_predictions` — the metric function shared by
  `train.py`'s promotion gate and `monitor_drift.py`'s live drift check — to raise a clear
  `ValueError` on an empty `y_true`/`y_proba`, a length mismatch between the two, or a
  `decision_threshold` outside `[0.0, 1.0]`, instead of letting a malformed upstream result
  (a bad train/test split, a reconciled Snowflake window that came back misaligned) surface
  as an opaque `sklearn`/`numpy` broadcast error several frames deeper
- Added `tests/test_evaluate.py`: the function's first direct unit tests, covering a perfect
  classifier, an all-below-threshold case (zero precision/recall without dividing by zero),
  threshold sensitivity, the plain-Python-float return contract, and the three new validation
  errors — closes a gap where `evaluate_predictions` was only ever exercised indirectly through
  `test_model_drift.py`'s mocked drift-check flow

## 2026-09-25 — Chargeback reconciliation feed populates CONFIRMED_FRAUD_OUTCOMES

- Added `snowflake/ddl/07_create_chargeback_outcomes_feed.sql`: `RAW.RAW_CHARGEBACK_OUTCOMES`
  table plus a `STG_RAW_CHARGEBACKS` external stage over a new `raw/chargebacks/` landing path,
  and `STAGING.STRM_RAW_CHARGEBACK_OUTCOMES` (append-only stream, resolved disputes only)
- Added `snowflake/snowpipe/pipe_chargeback_outcomes.sql`: `PIPE_RAW_CHARGEBACK_OUTCOMES`,
  auto-ingesting network settlement files via the existing `ADLS_EVENT_GRID_INT` notification
  integration, mirroring `pipe_transactions.sql`'s split from its RAW table DDL
- Added `snowflake/procedures/sp_reconcile_fraud_outcomes.sql`: `SP_RECONCILE_FRAUD_OUTCOMES`
  merges the latest resolved outcome per transaction from the stream into
  `MARTS.CONFIRMED_FRAUD_OUTCOMES` (issuer-confirmed fraud flag, `'chargeback:<network>'`
  outcome source), joined against `FCT_TRANSACTIONS` so an outcome for a not-yet-ingested
  transaction is skipped and picked up on a later run instead of erroring on the FK
- Added `snowflake/tasks/task_reconcile_fraud_outcomes.sql`: `TASK_RECONCILE_FRAUD_OUTCOMES`,
  stream-triggered with a daily 06:30 UTC schedule as a safety net, matching
  `TASK_REFRESH_MARTS`'s pattern — closes the gap where `05_create_fraud_outcomes.sql`'s
  `CONFIRMED_FRAUD_OUTCOMES` table existed (feeding `ml/src/monitor_drift.py`'s live drift
  check) but nothing had ever populated it
- Updated `docs/runbook.md`'s Snowflake bootstrap sequence with the new DDL/procedure/pipe/task
  files, added a Daily operation note on the reconciliation cadence, and a Common incidents row
  for a stalled `TASK_RECONCILE_FRAUD_OUTCOMES`
- Updated `docs/data_dictionary.md` with column definitions for `RAW_CHARGEBACK_OUTCOMES` and
  `CONFIRMED_FRAUD_OUTCOMES`

## 2026-09-24 — Merchant risk triage view for fraud-ops

- Added `snowflake/ddl/06_create_merchant_risk_view.sql`: `MARTS.VW_MERCHANT_RISK_SUMMARY`
  joins the static, offline-recomputed `DIM_MERCHANT.merchant_risk_score` against a rolling
  trailing-30-day flagged rate from `FCT_TRANSACTIONS`/`FRAUD_RISK_SCORES`, plus a
  `risk_score_divergence` column (live rate minus historical score) and a `risk_tier`
  bucket (`INSUFFICIENT_VOLUME` / `NORMAL` / `ELEVATED` / `HIGH`) so fraud-ops can spot a
  merchant trending hot before the next offline score recompute catches up to it
- Added `MARTS.VW_MERCHANT_RISK_TRIAGE_QUEUE` on top of it — `ELEVATED`/`HIGH` merchants only,
  worst flagged rate first — as the day's merchant review list
- Updated `docs/runbook.md`'s Snowflake bootstrap sequence to include the new DDL file, and
  added a Daily operation note pointing fraud-ops at the triage queue query
- Updated `docs/data_dictionary.md` with column definitions for both new views

## 2026-09-23 — Wire Databricks job deployment into CI

- Added `scripts/deploy_databricks_jobs.py`: reads every job config JSON under `databricks/jobs/`
  (`job_config.json`, `drift_monitor_job_config.json`), substitutes their `{{cluster_policy_id}}`
  / `{{storage_account}}` template placeholders from env vars (`render_job_config`), and
  create-or-updates each job via the Databricks Jobs API keyed on job name (`find_existing_job_id`
  + `deploy_job` — `jobs/create` if the name isn't found, `jobs/reset` in place if it is), so
  re-running on every push to `main` updates existing jobs instead of creating duplicates
- Added `.github/workflows/deploy-databricks-jobs.yml`: runs the new script on push to `main`
  when either a job config or the script itself changes, using `DATABRICKS_HOST`,
  `DATABRICKS_TOKEN`, `DATABRICKS_CLUSTER_POLICY_ID` and `DATABRICKS_STORAGE_ACCOUNT` repo
  secrets — closes the "provision `drift_monitor_job_config.json` as an actually-scheduled job
  once job deployment is wired into CI" item that had been sitting under Unreleased
- Added `requests==2.32.3` to `requirements.txt` (direct dependency of the new deploy script)
- Updated `docs/runbook.md`'s "Databricks workspace bootstrap" step to point at the new CI-driven
  deployment instead of the old manual `databricks jobs create --json-file ...` step
- Added `tests/test_deploy_databricks_jobs.py` covering placeholder substitution (including the
  missing-env-var error and the no-placeholder no-op case), job lookup by exact name match, and
  the create-vs-reset branch of `deploy_job` (mocked `requests`, no live workspace required)

## 2026-09-22 — Drift monitor now fails the job instead of only printing

- Added `raise_if_drifted` and a `DriftAlertError` exception to `ml/src/monitor_drift.py`: when
  `check_promotion_gate_drift` flags live degradation, the run now raises with
  `build_drift_alert_message`'s formatted body as the exception message instead of only printing
  it, so the Databricks job task exits non-zero and trips the job's own
  `email_notifications.on_failure` channel — closes the previously-planned on-call alert routing
  item
- Added `databricks/jobs/drift_monitor_job_config.json`: a single-node scheduled job config for
  `monitor_drift.py`, running daily after the main ETL job with `email_notifications.on_failure`
  routed to the same `data-eng-alerts@example.com` address as `job_config.json`
- Added `tests/test_model_drift.py` coverage for `raise_if_drifted` (raises with the alert body
  when drifted, no-ops otherwise) and an end-to-end `run_drift_check` → `raise_if_drifted` case

## 2026-09-21 — Live model-quality drift monitor
- Added `snowflake/ddl/05_create_fraud_outcomes.sql`: `MARTS.CONFIRMED_FRAUD_OUTCOMES` table for
  ground-truth fraud outcomes reconciled after the chargeback/dispute window closes, plus
  `VW_RECONCILED_SCORED_TRANSACTIONS`, a view joining it back against `FRAUD_RISK_SCORES` to the
  exact population the drift monitor scores against
- Added `ml/src/monitor_drift.py`: pulls the trailing reconciled window from that view
  (`load_reconciled_scores_from_snowflake`), recomputes live AUC-PR with the same
  `evaluate.py::evaluate_predictions` used at training time (`compute_live_auc_pr`, skipping
  silently below `MIN_RECONCILED_SAMPLES` to avoid a false alarm on a thin sample), and compares
  it back against `train.py`'s `PROMOTION_AUC_PR_THRESHOLD` promotion gate with a tolerance band
  (`check_promotion_gate_drift`) so live degradation is caught between scheduled retrains rather
  than only at the next training run; `build_drift_alert_message` formats the on-call-facing alert
  body, matching the ETL job's existing failure-alert tone; closes the previously-planned
  "model-quality drift monitor" item
- Added `tests/test_model_drift.py` covering the min-sample skip, both drifted/not-drifted branches
  of the gate comparison, the alert message contents, and the end-to-end `run_drift_check` flow
  (mocked Snowflake connector, no live warehouse required)

## 2026-09-19 — Databricks Model Serving endpoint for real-time inference
- Added `ml/src/serving.py`: deploys the registered `fraud-risk-classifier` model behind a
  Databricks Model Serving endpoint (`build_endpoint_config`, `deploy_serving_endpoint` —
  create-or-update against the current `Production` version, `wait_until_ready`) and a
  synchronous scoring helper (`build_scoring_payload`, `score_transaction`) for authorization-time
  calls, mirroring `inference.py::score_batch`'s batch path
- Added `databricks-sdk==0.28.0` to `requirements.txt`
- Updated `architecture.md`'s Machine Learning section to point at the now-deployed real-time
  path instead of describing it as documented-but-not-deployed
- Added `tests/test_serving.py` covering the endpoint config shape, scoring payload
  validation, and the create-vs-update deploy branch (mocked `WorkspaceClient`, no live
  workspace required)

## 2026-09-18 — Windowed fraud-velocity features on the streaming Bronze table
- Added `databricks/src/transformations/streaming_fraud_features.py`: sliding-window
  transaction count/sum/distinct-merchant-category aggregation per account
  (`add_windowed_velocity_features`), a spike-candidate flag on top of it
  (`add_velocity_spike_flag`), and a watermark-bounded append-mode Delta sink
  (`write_windowed_features_stream`)
- Added `databricks/notebooks/06_streaming_fraud_velocity_features.py`: reads the streaming
  Bronze card-authorization table from `05_streaming_card_auth_ingestion.py`, applies the same
  late-arrival watermark, and writes windowed velocity features directly on the stream instead
  of waiting for the next `04_feature_engineering.py` batch run; closes the previously-planned
  "windowed fraud-velocity features on the new streaming Bronze table" item
- Added `tests/test_streaming_fraud_features.py` covering the windowed aggregation and the
  spike-flag thresholds

## 2026-09-16 — Streaming card-authorization ingestion (prototype)
- Added `databricks/src/utils/streaming_io.py`: Auto Loader (`cloudFiles`) read helper with a
  pinned schema, a shared batch/streaming late-arrival watermark helper, and an append-only
  Delta streaming sink on a fixed `processingTime` trigger
- Added `databricks/notebooks/05_streaming_card_auth_ingestion.py`: near-real-time Bronze
  ingestion for card-network authorization events, landing within seconds instead of waiting
  for the next daily batch window; first slice of the previously-planned streaming ingestion
  path (windowed feature engineering on the stream is the next slice)
- Added `tests/test_streaming_io.py` covering the pinned stream schema and the watermark helper

## 2026-09-16 — Initial release
- Terraform modules: resource group, networking (VNet-injected Databricks), ADLS Gen2 (medallion containers), Key Vault, Databricks workspace + cluster policy, Azure Data Factory
- ADF pipelines: `pl_ingest_raw_transactions`, `pl_orchestrate_full_pipeline`, daily + event-based triggers
- Databricks: Bronze/Silver/Gold PySpark notebooks, reusable `src/` transformation + IO modules, job config
- Snowflake: RAW/STAGING/MARTS schemas, Snowpipe, Streams & Tasks, stored procedure for mart refresh
- ML: synthetic-data-capable training pipeline, MLflow tracking/registry integration, batch inference, model card
- CI/CD: GitHub Actions for lint/test and Terraform plan-on-PR
- Docs: architecture write-up, data dictionary, operations runbook
