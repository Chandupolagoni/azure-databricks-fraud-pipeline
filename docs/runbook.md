# Operations Runbook

## Initial deployment

1. **Terraform backend**: create a storage account/container for remote state before first `init` (`terraform init -backend-config=...`).
2. **Provision infrastructure**:
   ```bash
   cd terraform
   terraform init -backend-config=environments/dev.backend.hcl
   terraform plan -var-file=environments/dev.tfvars
   terraform apply -var-file=environments/dev.tfvars
   ```
3. **Populate Key Vault secrets** (out-of-band, not via Terraform state): Snowflake loader password, landing storage connection string, Databricks PAT for ADF's linked service.
4. **Databricks workspace bootstrap**:
   - Attach this repo via Databricks Repos (`/Repos/fraud-platform`)
   - Job deployment (`databricks/jobs/job_config.json` and `databricks/jobs/drift_monitor_job_config.json`) is handled by the
     `Deploy Databricks Jobs` GitHub Actions workflow on every push to `main` that touches either file
     (`scripts/deploy_databricks_jobs.py`, create-or-update via the Jobs API keyed on job name) — no manual `databricks jobs create` needed
     after the first `main` push that carries this bootstrap step; requires the `DATABRICKS_HOST`, `DATABRICKS_TOKEN`,
     `DATABRICKS_CLUSTER_POLICY_ID` and `DATABRICKS_STORAGE_ACCOUNT` repo secrets to be set first
   - Create the secret scope backed by Key Vault (`databricks secrets create-scope --scope fraud-platform-kv-scope --scope-backend-type AZURE_KEYVAULT ...`)
5. **Snowflake bootstrap** (run in order):
   ```bash
   snowsql -f snowflake/ddl/01_create_database_schema.sql
   snowsql -f snowflake/ddl/02_create_raw_tables.sql
   snowsql -f snowflake/ddl/03_create_curated_tables.sql
   snowsql -f snowflake/ddl/04_create_marts.sql
   snowsql -f snowflake/ddl/05_create_fraud_outcomes.sql
   snowsql -f snowflake/ddl/06_create_merchant_risk_view.sql
   snowsql -f snowflake/ddl/07_create_chargeback_outcomes_feed.sql
   snowsql -f snowflake/ddl/08_create_account_velocity_watchlist.sql
   snowsql -f snowflake/ddl/09_create_model_confusion_matrix_view.sql
   snowsql -f snowflake/ddl/10_create_chargeback_reconciliation_lag_view.sql
   snowsql -f snowflake/ddl/11_create_task_failure_monitor_view.sql
   snowsql -f snowflake/procedures/sp_load_fraud_marts.sql
   snowsql -f snowflake/procedures/sp_reconcile_fraud_outcomes.sql
   snowsql -f snowflake/snowpipe/pipe_transactions.sql
   snowsql -f snowflake/snowpipe/pipe_chargeback_outcomes.sql
   snowsql -f snowflake/tasks/task_refresh_marts.sql
   snowsql -f snowflake/tasks/task_reconcile_fraud_outcomes.sql
   ```
6. **ADF**: import `adf/pipelines`, `adf/datasets`, `adf/linkedServices`, `adf/triggers` via the ADF `Publish` workflow or `az datafactory` CLI; update the Snowflake/landing linked service connection strings to point at the real Key Vault secrets. Coordinate with the landing-zone export job owners to write `landing/_control/manifest_<ingestDate>.json` (a JSON array of `{"sourceSystem": "..."}` entries, one per source system whose files have landed) before `tr_daily_schedule` fires each day — `pl_ingest_raw_transactions`'s `LookupSourceFileManifest` activity reads this file via `ds_landing_manifest` to decide which `ds_landing_source_file` folders `ForEachSourceFile` copies into `raw/`.
7. **Publish the daily trigger**: `az datafactory trigger start --trigger-name tr_daily_schedule ...`
8. **Verify audit logging**: confirm the storage account's blob-service diagnostic setting landed against the new Log Analytics workspace: `az monitor diagnostic-settings list --resource <storage_account_id>/blobServices/default` should show `diag-<name_prefix>-storage-blob` pointing at `law-<name_prefix>` (`module.monitoring.log_analytics_workspace_id` in the `terraform apply` output). Do the same for Key Vault: `az monitor diagnostic-settings list --resource <key_vault_id>` should show `diag-<name_prefix>-key-vault` pointing at the same workspace. Do the same for the Data Factory: `az monitor diagnostic-settings list --resource <data_factory_id>` should show `diag-<name_prefix>-adf` pointing at the same workspace.

## Daily operation

- `tr_daily_schedule` fires `pl_orchestrate_full_pipeline` at 05:00 UTC.
- On failure, `NotifyOnFailure` posts to the ops webhook; check the ADF pipeline run in the Azure portal for the failing activity, then the corresponding Databricks job run for stack traces.
- Snowpipe ingestion lag can be checked with `SELECT * FROM TABLE(INFORMATION_SCHEMA.PIPE_USAGE_HISTORY(...))`.
- Fraud-ops merchant review: `SELECT * FROM FRAUD_PLATFORM.MARTS.VW_MERCHANT_RISK_TRIAGE_QUEUE` lists merchants whose trailing 30-day flagged rate is `ELEVATED` or `HIGH`, worst first — this is the "merchants to review today" list. A merchant sitting at `HIGH` with a large `risk_score_divergence` (live rate far above `historical_risk_score`) is a candidate for an out-of-band `DIM_MERCHANT.merchant_risk_score` update ahead of the next offline recompute.
- Fraud-ops account review: `SELECT * FROM FRAUD_PLATFORM.MARTS.VW_ACCOUNT_VELOCITY_TRIAGE_QUEUE` lists accounts whose trailing 7-day flagged rate is `ELEVATED` or `HIGH`, worst first then by distinct merchant spread — this is the "accounts to review today" list, the account-side counterpart to the merchant triage queue above. A high `distinct_merchants_7d` alongside a high `flagged_rate_7d` is a card-testing / account-takeover pattern worth escalating ahead of the next offline `DIM_CUSTOMER.risk_segment` recompute.
- Card-testing burst review: `SELECT * FROM FRAUD_PLATFORM.MARTS.VW_CARD_TESTING_TRIAGE_QUEUE` lists accounts with a cluster of sub-$2 transactions across multiple merchants in the trailing hour, worst first by distinct merchant spread — unlike the account velocity triage queue above, this is tuned for a card-testing attack's minutes-long cadence and small dollar amounts, not the days-long/flagged-rate signal that view catches. A `HIGH` row is worth a same-day call to the account holder before the fraudster moves on to a large purchase on the now-confirmed-live card.
- Chargeback reconciliation: `TASK_RECONCILE_FRAUD_OUTCOMES` merges resolved dispute outcomes from `RAW.RAW_CHARGEBACK_OUTCOMES` into `MARTS.CONFIRMED_FRAUD_OUTCOMES` (daily at 06:30 UTC, or as soon as a settlement file lands via `PIPE_RAW_CHARGEBACK_OUTCOMES`). This is what feeds the live drift monitor (`ml/src/monitor_drift.py`) — if `VW_RECONCILED_SCORED_TRANSACTIONS` stops growing day over day, check `SHOW TASKS LIKE 'TASK_RECONCILE_FRAUD_OUTCOMES'` and `SELECT SYSTEM$PIPE_STATUS('PIPE_RAW_CHARGEBACK_OUTCOMES')` before assuming the model itself has gone quiet on drift.
- Chargeback backlog review: `SELECT * FROM FRAUD_PLATFORM.MARTS.VW_CHARGEBACK_RECONCILIATION_SLA_BREACH_QUEUE` lists open disputes past the T+90 day SLA window, or stuck with `awaiting_transaction_ingest = TRUE`, oldest first — the latter is a distinct failure mode from a slow issuer: it means the disputed `transaction_id` hasn't landed in `FCT_TRANSACTIONS` yet, so `TASK_RECONCILE_FRAUD_OUTCOMES` above will keep skipping it every run regardless of how long it waits; chase the ingestion pipeline for that transaction, not the chargeback feed.
- Model quality review: `SELECT * FROM FRAUD_PLATFORM.MARTS.VW_MODEL_PRECISION_RECALL_TREND_30D` gives the model owner a day-by-day precision/recall/false-positive-rate breakdown over the trailing 30 days without pulling the drift job's logs — a precision_score drop with recall_score flat usually means a flagging-threshold or feature-drift issue worth a `monitor_drift.py` deep-dive before the next scheduled check catches it.
- Storage cost check: the ADLS lifecycle management policy (`terraform/modules/storage/main.tf`) tiers `raw/` blobs to Cool/Archive and deletes stale `checkpoints/` blobs automatically — no manual action needed day to day, but if a storage cost spike shows up, confirm the policy is still `enabled` (`az storage account management-policy show --account-name <account>`) before assuming ingestion volume grew.
- Audit log review: storage blob read/write/delete events are queryable in the `law-<name_prefix>` Log Analytics workspace, e.g. `StorageBlobLogs | where OperationName == "DeleteBlob" | where TimeGenerated > ago(1d)` to review the day's deletes against the raw zone's immutable-by-convention expectation.
- Secret access review: Key Vault reads/writes land in the same workspace, e.g. `AzureDiagnostics | where ResourceProvider == "MICROSOFT.KEYVAULT" | where Category == "AuditEvent" | where TimeGenerated > ago(1d)` — useful when a credential needs to be rotated and the on-call needs to confirm which identities (Terraform deployer, Databricks secret-scope reads) actually touched it recently.
- Pipeline run audit review: ADF activity/pipeline/trigger runs land in the same workspace, e.g. `ADFActivityRun | where TimeGenerated > ago(1d) | where Status == "Failed"` — useful for correlating a failed `pl_ingest_raw_transactions` run against the Key Vault secret reads and Databricks job runs it triggered, all from the one workspace instead of stitching together three separate activity logs.
- ADF pipeline failure alert: `alert-<name_prefix>-adf-pipeline-failure` pages the same action group as the mass-blob-delete alert the moment failed `PipelineRuns` exceed `adf_pipeline_failure_alert_threshold` in a `adf_pipeline_failure_alert_window_minutes` window (default: any failure, immediately) — on-call should not need to wait for the pipeline-run audit review above to notice a failure.
- Dormant-account reactivation review: `SELECT * FROM FRAUD_PLATFORM.MARTS.VW_DORMANT_ACCOUNT_REACTIVATION_TRIAGE_QUEUE` lists accounts that transacted again after a trailing-7-day-recent, >=60-day silent gap, longest-dormant first then by reactivation amount -- unlike the velocity/card-testing queues above, this isn't about unusual activity *within* a window, it's about an account that was silent for months (often a sign of a forgotten or abandoned account) suddenly transacting again, a common account-takeover pattern. A `HIGH` row (>=180 days dormant) paired with a large `reactivation_amount` is worth a same-day account-holder contact before a second, larger transaction follows.
- Databricks job failure alert: `alert-<name_prefix>-databricks-job-failure` pages the same action group the moment failed Databricks job runs (the `jobs` diagnostic log category on the workspace) exceed `databricks_job_failure_alert_threshold` in a `databricks_job_failure_alert_window_minutes` window (default: any failure, immediately) -- the compute-side counterpart to the ADF pipeline-failure alert above, covering `job_config.json`'s Bronze/Silver/Gold job and `drift_monitor_job_config.json` directly instead of relying on a stalled downstream table to notice.
- Task failure review: `SELECT * FROM FRAUD_PLATFORM.MARTS.VW_TASK_FAILURE_MONITOR` lists any `TASK_REFRESH_MARTS`/`TASK_REFRESH_FRAUD_SCORES`/`TASK_RECONCILE_FRAUD_OUTCOMES` run that failed in the trailing 7 days (subject to `ACCOUNT_USAGE`'s normal replication lag, up to ~2 hours) — the warehouse-side counterpart to the ADF pipeline-failure alert above, since a failed task otherwise only surfaces indirectly via a stalled downstream table. `VW_TASK_FAILURE_CASCADE_CHECK` flags the case where `TASK_REFRESH_MARTS` failed and `TASK_REFRESH_FRAUD_SCORES` never ran as a result (its `AFTER` dependency was never satisfied), which looks identical to "nothing to do today" unless you check the root task first.
- Impossible-travel review: `SELECT * FROM FRAUD_PLATFORM.MARTS.VW_IMPOSSIBLE_TRAVEL_TRIAGE_QUEUE` lists accounts whose most recent transaction landed in a different country than the one right before it, too soon for plausible travel (<3h), shortest gap first then by flagged amount — unlike the triage queues above (which look at volume, cadence, or dormancy), this is the only one driven by *where* the transaction came from; a `CRITICAL` row (<1h gap) with a large `flagged_amount` is worth a same-day card freeze pending account-holder confirmation of which location is legitimate.

## Retraining the fraud model

```bash
cd ml/src
python train.py --delta-path abfss://curated@<account>.dfs.core.windows.net/gold/fraud_features \
                 --labels-path abfss://curated@<account>.dfs.core.windows.net/gold/fraud_labels
```

Review the MLflow run in the tracking UI; if `auc_pr` clears the gate the model auto-promotes to `Staging`. Manual review + `Production` promotion is done via the MLflow Model Registry UI or `MlflowClient.transition_model_version_stage`.

## Common incidents

| Symptom | Likely cause | First step |
|---|---|---|
| ADF copy activity failing on landing files | Source file schema drift | Check `LookupSourceFileManifest` output vs. `ds_landing_source_file` schema |
| `ForEachSourceFile` iteration fails after retries, not on the first attempt | `CopyToRawZone`'s retry policy (3 retries, 30s apart) exhausted -- a landing-zone outage or storage throttling lasting longer than ~2 minutes, not a one-off blip | Check the landing storage account's own health/throttling metrics before re-running; a transient blip alone would have self-healed within the retry policy |
| `ForEachSourceFile` runs zero iterations (no copy failures, but nothing lands in `raw/`) | `landing/_control/manifest_<ingestDate>.json` is missing, empty, or wasn't refreshed for today | Confirm the landing export job wrote today's manifest with an entry per expected `sourceSystem` before `tr_daily_schedule` fired; re-run `pl_ingest_raw_transactions` once it's in place |
| Databricks job stuck / OOM | Skewed partition or undersized job cluster | Check Spark UI stage metrics; consider raising `autoscale.max_workers` in `job_config.json` |
| Snowpipe not ingesting new files | Event Grid notification integration misconfigured | `ALTER PIPE ... REFRESH` to manually backfill, then check the notification integration |
| `TASK_REFRESH_MARTS` not running | Task suspended or stream has no new data | `SHOW TASKS`, `SELECT SYSTEM$STREAM_HAS_DATA(...)` |
| `CONFIRMED_FRAUD_OUTCOMES` not growing | `TASK_RECONCILE_FRAUD_OUTCOMES` suspended, or no settlement files have landed in `raw/chargebacks/` | `SHOW TASKS LIKE 'TASK_RECONCILE_FRAUD_OUTCOMES'`; `ALTER PIPE PIPE_RAW_CHARGEBACK_OUTCOMES REFRESH` to manually backfill |
| Old raw-zone files unexpectedly in Cool/Archive tier | Lifecycle management policy tiering working as intended, not a fault | Rehydrate via `az storage blob set-tier --tier Hot` before reading if a job needs Hot-tier latency; adjust `raw_zone_cool_tier_after_days`/`raw_zone_archive_after_days` in the environment tfvars if the schedule is too aggressive |
| No rows in `StorageBlobLogs` for a resource that's clearly getting traffic | Diagnostic setting missing or misconfigured (e.g. deployed before the storage account, or targeting the wrong `target_resource_id`) | `az monitor diagnostic-settings list --resource <storage_account_id>/blobServices/default`; re-`terraform apply` the `monitoring` module if the setting is absent |
| No rows for `AzureDiagnostics` with `Category == "AuditEvent"` on the Key Vault despite known secret reads | Key Vault diagnostic setting missing or misconfigured (e.g. deployed before the vault, or targeting the wrong `target_resource_id`) | `az monitor diagnostic-settings list --resource <key_vault_id>`; re-`terraform apply` the `monitoring` module if the setting is absent |
| No rows in `ADFActivityRun`/`ADFPipelineRun` despite pipelines clearly running | Data Factory diagnostic setting missing or misconfigured (e.g. deployed before the factory, or targeting the wrong `target_resource_id`) | `az monitor diagnostic-settings list --resource <data_factory_id>`; re-`terraform apply` the `monitoring` module if the setting is absent |
| Databricks job-failure alert not firing despite a known failed run | Alert deployed before the `jobs` diagnostic log category was added to the workspace diagnostic setting, or `databricks_job_failure_alert_threshold` raised too high for the environment | Confirm `alert-<name_prefix>-databricks-job-failure` exists and is `enabled` (`az monitor scheduled-query show`); check the environment tfvars `databricks_job_failure_alert_threshold`/`_window_minutes` against expected failure volume |
| ADF pipeline-failure alert not firing despite a known failed run | Alert deployed before the `data_factory` diagnostic setting, or `adf_pipeline_failure_alert_threshold` raised too high for the environment | Confirm `alert-<name_prefix>-adf-pipeline-failure` exists and is `enabled` (`az monitor scheduled-query show`); check the environment tfvars `adf_pipeline_failure_alert_threshold`/`_window_minutes` against expected failure volume |
| `silver_transformations` task fails with `DataQualityAlertError` | Quarantine rate cleared `QUARANTINE_RATE_THRESHOLD` (2%) on a batch of at least `MIN_ROWS_FOR_CHECK` rows — usually an upstream schema change or a bad source batch, not a code bug | Query `transactions_quarantine` for the run's load date to see which DQ rule(s) are failing (null/non-positive `amount`, null `transaction_id`/`account_id`, malformed `country_code`); confirm with the upstream source owner before re-running |
| `bronze_card_network_stream_quarantine` growing while `bronze_card_network_stream` looks under-volume | Source side sending a field `card_auth_stream_schema` doesn't expect (schema change) or a type mismatch (e.g. `amount` as a string) — Auto Loader's `rescuedDataColumn` is catching it instead of silently nulling the column | Query the quarantine Delta path's `_rescued_data` column (raw JSON) for the run's window to see the actual field/value that failed; coordinate a schema fix with the card-network source owner before widening `card_auth_stream_schema` to match |
| `VW_ACCOUNT_VELOCITY_TRIAGE_QUEUE` empty or thin even though volume looks normal | Most accounts sitting below the `MIN` 5-txn-in-window floor (`INSUFFICIENT_VOLUME`), or `FRAUD_RISK_SCORES` lagging `FCT_TRANSACTIONS` for the window | Check `TASK_REFRESH_FRAUD_SCORES` ran for the trailing 7 days; a thin queue from low per-account volume isn't itself an incident, but a lagging scores table is |
| `TASK_REFRESH_MARTS`/`TASK_REFRESH_FRAUD_SCORES`/`TASK_RECONCILE_FRAUD_OUTCOMES` failed silently | Query error (e.g. a Snowpipe schema drift feeding a bad row into `SP_LOAD_FRAUD_MARTS`, or a warehouse resize/suspend mid-run) | `SELECT * FROM FRAUD_PLATFORM.MARTS.VW_TASK_FAILURE_MONITOR` for the `error_code`/`error_message`; if the failed task is `TASK_REFRESH_MARTS`, also check `VW_TASK_FAILURE_CASCADE_CHECK` for `fraud_scores_never_ran = TRUE` since the child task won't itself show as failed |
| `VW_DORMANT_ACCOUNT_REACTIVATION_TRIAGE_QUEUE` empty despite a known reactivated-account report | Not itself a fault -- the 60/180-day dormancy tiers and 7-day recency cutoff are starting points; a reactivation older than 7 days or a gap just under 60 days won't surface here | Cross-check the account's raw `FCT_TRANSACTIONS` history directly for the reported window; consider widening the recency cutoff or lowering the dormancy threshold if this recurs |
| `VW_CARD_TESTING_TRIAGE_QUEUE` empty despite a known stolen-card report | Not itself a fault — the $2.00/1-hour thresholds are starting points, and a card-testing attack that uses larger per-swipe amounts or spaces transactions further apart than an hour won't clear them | Cross-check the account's raw `FCT_TRANSACTIONS` history for the reported window directly; consider widening the view's amount ceiling or window if this recurs |
