# Centralized audit logging for the platform's data-plane resources.
#
# Financial-services data handling requires an auditable trail of who read, wrote, or
# deleted data in the ADLS Gen2 storage account (see architecture.md's Storage section) —
# access controls (firewall + VNet rules, private endpoints) restrict *who can reach* the
# account, but don't by themselves produce a queryable log of what happened. This module
# provisions the Log Analytics workspace and wires the storage account's blob-service
# diagnostic logs into it, kept as its own module (rather than folded into the storage
# module) so other resources can send diagnostics to the same shared workspace later
# without duplicating the workspace resource.

resource "azurerm_log_analytics_workspace" "this" {
  name                = "law-${var.name_prefix}"
  resource_group_name = var.resource_group_name
  location            = var.location
  sku                 = "PerGB2018"
  retention_in_days   = var.log_retention_days

  tags = var.tags
}

# Blob read/write/delete audit logs plus transaction metrics for the ADLS storage account.
# Diagnostic settings for the account's other services (queue/table/file) aren't added
# since the platform only uses the blob/ADLS Gen2 surface.
resource "azurerm_monitor_diagnostic_setting" "storage_blob" {
  name                       = "diag-${var.name_prefix}-storage-blob"
  target_resource_id         = "${var.storage_account_id}/blobServices/default"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category = "StorageRead"
  }

  enabled_log {
    category = "StorageWrite"
  }

  enabled_log {
    category = "StorageDelete"
  }

  metric {
    category = "Transaction"
    enabled  = true
  }
}

# Workspace-level audit logs for the Databricks workspace, sent to the same shared
# Log Analytics workspace as the storage account's blob logs above (rather than a second
# workspace) so an investigator can correlate "who touched the data" with "who touched the
# compute/notebooks that produced or read it" in one place. Scoped to the categories that
# matter for an audit trail rather than every category Databricks exposes:
#   - accounts: login, user/group/permission changes on the workspace itself
#   - clusters: cluster create/edit/delete/resize, since job clusters run under the
#     etl-job-policy defined in modules/databricks and any drift from that policy should
#     be traceable
#   - notebook: notebook command/run history, covering ad-hoc access to Silver/Gold data
#     that doesn't go through the scheduled job_config.json path
#   - secrets: reads/writes against the fraud-platform-kv-scope secret scope backing the
#     Key Vault-sourced Snowflake/ADLS credentials (modules/databricks, modules/key-vault)
#   - workspace: workspace object create/delete/rename (notebooks, folders, repos)
resource "azurerm_monitor_diagnostic_setting" "databricks_workspace" {
  name                       = "diag-${var.name_prefix}-databricks"
  target_resource_id         = var.databricks_workspace_id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category = "accounts"
  }

  enabled_log {
    category = "clusters"
  }

  enabled_log {
    category = "notebook"
  }

  enabled_log {
    category = "secrets"
  }

  enabled_log {
    category = "workspace"
  }

  # Job run lifecycle events (run start/success/failure), feeding the
  # databricks_job_failure alert below. Kept in this same diagnostic setting rather than a
  # second one, consistent with how clusters/notebook/secrets/workspace are already combined
  # here.
  enabled_log {
    category = "jobs"
  }
}

# Key Vault secret-access audit logs into the same shared Log Analytics workspace. Every
# Snowflake/ADLS credential the platform's Databricks jobs and ADF linked services resolve
# at runtime comes through this Key Vault (fraud-platform-kv-scope, modules/key-vault), so
# "who read or wrote which secret, and when" is exactly the kind of access financial-services
# audit requirements expect to be queryable - without this, the data-plane (storage) and
# compute-plane (databricks_workspace) trails above existed, but the credentials backing
# both of them had none of their own.
resource "azurerm_monitor_diagnostic_setting" "key_vault" {
  name                       = "diag-${var.name_prefix}-key-vault"
  target_resource_id         = var.key_vault_id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category = "AuditEvent"
  }

  metric {
    category = "AllMetrics"
    enabled  = true
  }
}

# Pipeline/activity/trigger run audit logs for the Data Factory, into the same shared
# Log Analytics workspace as the storage/Databricks/Key Vault diagnostic logs above. ADF
# resolves the Snowflake/landing credentials for pl_ingest_raw_transactions and
# pl_orchestrate_full_pipeline out of this platform's Key Vault at runtime (modules/key-vault),
# so an investigator correlating "who touched this secret" (key_vault diagnostic setting
# above) with "which pipeline run actually used it" previously had no ADF-side trail to
# pivot into - this closes that gap, completing the ingestion-through-compute audit chain
# (ADF -> Databricks -> storage) started by the diagnostic settings above.
resource "azurerm_monitor_diagnostic_setting" "data_factory" {
  name                       = "diag-${var.name_prefix}-adf"
  target_resource_id         = var.data_factory_id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category = "ActivityRuns"
  }

  enabled_log {
    category = "PipelineRuns"
  }

  enabled_log {
    category = "TriggerRuns"
  }
}

# Notification target for log-based alerts defined below. Kept as a single shared action
# group (rather than one per alert) since this module currently has one alert, and any
# future log-based alert on this workspace can reuse it.
resource "azurerm_monitor_action_group" "data_alerts" {
  name                = "ag-${var.name_prefix}-data-alerts"
  resource_group_name = var.resource_group_name
  short_name          = "fraudalrt"

  dynamic "email_receiver" {
    for_each = var.alert_notification_emails
    content {
      name                    = "email-${replace(email_receiver.value, "/[^a-zA-Z0-9]/", "-")}"
      email_address           = email_receiver.value
      use_common_alert_schema = true
    }
  }

  tags = var.tags
}

# Log-based alert on the StorageDelete diagnostic logs ingested above. The diagnostic
# setting on its own only makes delete activity *queryable after the fact* — an
# investigator reviewing it after a raw/curated zone has already been wiped is too slow
# to matter for a financial platform. This closes that gap by firing in near-real-time
# when successful blob deletes against the storage account spike past a normal-operations
# baseline, catching an accidental mass delete or a compromised credential/job before it
# runs to completion.
resource "azurerm_monitor_scheduled_query_rules_alert_v2" "mass_blob_delete" {
  name                = "alert-${var.name_prefix}-mass-blob-delete"
  resource_group_name = var.resource_group_name
  location            = var.location

  evaluation_frequency = "PT${var.mass_delete_alert_window_minutes}M"
  window_duration      = "PT${var.mass_delete_alert_window_minutes}M"
  scopes               = [azurerm_log_analytics_workspace.this.id]
  severity             = 1

  criteria {
    query = <<-QUERY
      AzureDiagnostics
      | where ResourceProvider == "MICROSOFT.STORAGE"
      | where Category == "StorageDelete"
      | where StatusText == "Success"
      | summarize DeleteCount = count()
    QUERY

    time_aggregation_method = "Count"
    threshold                = var.mass_delete_alert_threshold
    operator                 = "GreaterThan"

    failing_periods {
      minimum_failing_periods_to_trigger_alert = 1
      number_of_evaluation_periods             = 1
    }
  }

  action {
    action_groups = [azurerm_monitor_action_group.data_alerts.id]
  }

  description  = "Successful StorageDelete operations against the ADLS storage account exceeded ${var.mass_delete_alert_threshold} within a ${var.mass_delete_alert_window_minutes}-minute window."
  display_name = "Mass blob delete detected — ${var.name_prefix}"
  enabled      = true
  tags         = var.tags
}

# Log-based alert on the ADF pipeline-run audit logs ingested above (data_factory
# diagnostic setting). Unlike the mass-blob-delete alert above, a failed pipeline run is
# never expected during normal operation (not even in dev, where mass-delete churn from
# test-fixture teardown is normal) — so this alerts on the first failure in a window by
# default (var.adf_pipeline_failure_alert_threshold = 0) rather than waiting for a spike.
# Without this, a failed pl_ingest_raw_transactions or pl_orchestrate_full_pipeline run
# only surfaced the next time someone happened to query ADFPipelineRun/ADFActivityRun or
# noticed downstream Gold/Snowflake tables hadn't refreshed — both are after-the-fact.
resource "azurerm_monitor_scheduled_query_rules_alert_v2" "adf_pipeline_failure" {
  name                = "alert-${var.name_prefix}-adf-pipeline-failure"
  resource_group_name = var.resource_group_name
  location            = var.location

  evaluation_frequency = "PT${var.adf_pipeline_failure_alert_window_minutes}M"
  window_duration      = "PT${var.adf_pipeline_failure_alert_window_minutes}M"
  scopes               = [azurerm_log_analytics_workspace.this.id]
  severity             = 1

  criteria {
    query = <<-QUERY
      AzureDiagnostics
      | where ResourceProvider == "MICROSOFT.DATAFACTORY"
      | where Category == "PipelineRuns"
      | where Status == "Failed"
      | summarize FailureCount = count()
    QUERY

    time_aggregation_method = "Count"
    threshold                = var.adf_pipeline_failure_alert_threshold
    operator                 = "GreaterThan"

    failing_periods {
      minimum_failing_periods_to_trigger_alert = 1
      number_of_evaluation_periods             = 1
    }
  }

  action {
    action_groups = [azurerm_monitor_action_group.data_alerts.id]
  }

  description  = "ADF pipeline runs failed more than ${var.adf_pipeline_failure_alert_threshold} time(s) within a ${var.adf_pipeline_failure_alert_window_minutes}-minute window."
  display_name = "ADF pipeline failure detected — ${var.name_prefix}"
  enabled      = true
  tags         = var.tags
}


# Log-based alert on the Databricks workspace's job-run log category ingested above (the
# "jobs" enabled_log added to the databricks_workspace diagnostic setting). The ADF
# pipeline-failure alert above covers a failed pl_ingest_raw_transactions/
# pl_orchestrate_full_pipeline run, but neither that alert nor the workspace-level
# accounts/clusters/notebook/secrets/workspace audit logs already ingested say anything about
# a Databricks job itself failing (e.g. job_config.json's Bronze/Silver/Gold job, or
# drift_monitor_job_config.json) -- previously that only surfaced via the Databricks Jobs UI
# or a stalled downstream Gold/Snowflake table, both after-the-fact. Defaults to firing on the
# first failure in a window, matching adf_pipeline_failure's reasoning: a failed scheduled job
# run is not expected in normal operation.
resource "azurerm_monitor_scheduled_query_rules_alert_v2" "databricks_job_failure" {
  name                = "alert-${var.name_prefix}-databricks-job-failure"
  resource_group_name = var.resource_group_name
  location            = var.location

  evaluation_frequency = "PT${var.databricks_job_failure_alert_window_minutes}M"
  window_duration      = "PT${var.databricks_job_failure_alert_window_minutes}M"
  scopes               = [azurerm_log_analytics_workspace.this.id]
  severity             = 1

  criteria {
    query = <<-QUERY
      DatabricksJobs
      | where ActionName == "runFailed"
      | summarize FailureCount = count()
    QUERY

    time_aggregation_method = "Count"
    threshold                = var.databricks_job_failure_alert_threshold
    operator                 = "GreaterThan"

    failing_periods {
      minimum_failing_periods_to_trigger_alert = 1
      number_of_evaluation_periods             = 1
    }
  }

  action {
    action_groups = [azurerm_monitor_action_group.data_alerts.id]
  }

  description  = "Databricks job runs failed more than ${var.databricks_job_failure_alert_threshold} time(s) within a ${var.databricks_job_failure_alert_window_minutes}-minute window."
  display_name = "Databricks job failure detected — ${var.name_prefix}"
  enabled      = true
  tags         = var.tags
}

# Log-based alert on the Key Vault AuditEvent diagnostic logs ingested above (the
# key_vault diagnostic setting). The existing secret-access review (docs/runbook.md's
# Daily operation section) only surfaces a denied/failed Key Vault call when someone
# happens to go looking for it -- for a financial platform, a burst of denied
# GetSecret/SetSecret calls (a misconfigured app registration hitting the wrong vault,
# an expired access policy, or a credential actually being probed) deserves the same
# near-real-time page the mass-blob-delete and pipeline/job-failure alerts above already
# give their respective resources, rather than waiting on a human to query AuditEvent.
# Unlike those alerts, a handful of denied calls happens occasionally in normal operation
# (an app redeployed with a stale access policy, a one-off typo'd secret name), so this
# defaults to a small positive threshold rather than paging on the first failure.
resource "azurerm_monitor_scheduled_query_rules_alert_v2" "key_vault_access_denied" {
  name                = "alert-${var.name_prefix}-key-vault-access-denied"
  resource_group_name = var.resource_group_name
  location            = var.location

  evaluation_frequency = "PT${var.key_vault_access_denied_alert_window_minutes}M"
  window_duration      = "PT${var.key_vault_access_denied_alert_window_minutes}M"
  scopes               = [azurerm_log_analytics_workspace.this.id]
  severity             = 1

  criteria {
    query = <<-QUERY
      AzureDiagnostics
      | where ResourceProvider == "MICROSOFT.KEYVAULT"
      | where Category == "AuditEvent"
      | where ResultType != "Success"
      | summarize DeniedCount = count()
    QUERY

    time_aggregation_method = "Count"
    threshold                = var.key_vault_access_denied_alert_threshold
    operator                 = "GreaterThan"

    failing_periods {
      minimum_failing_periods_to_trigger_alert = 1
      number_of_evaluation_periods             = 1
    }
  }

  action {
    action_groups = [azurerm_monitor_action_group.data_alerts.id]
  }

  description  = "Denied/failed Key Vault operations exceeded ${var.key_vault_access_denied_alert_threshold} within a ${var.key_vault_access_denied_alert_window_minutes}-minute window."
  display_name = "Key Vault access denied spike — ${var.name_prefix}"
  enabled      = true
  tags         = var.tags
}

# Metric alert on the ADLS storage account's UsedCapacity metric. The log-based alerts
# above (mass_blob_delete, adf_pipeline_failure, databricks_job_failure,
# key_vault_access_denied) all watch for something going *wrong* in near-real-time; this one
# instead watches a slow-moving capacity-planning signal that none of them cover -- for a
# financial platform ingesting daily transaction/core-banking files indefinitely, an account
# creeping toward its practical capacity ceiling fails silently (writes start erroring, or
# ADF/Databricks jobs start timing out against a throttled account) unless someone is
# checking storage metrics by hand. UsedCapacity is a platform metric (no diagnostic setting
# required, unlike the log-based alerts above), so this only needs the storage account's
# resource ID as its scope.
resource "azurerm_monitor_metric_alert" "storage_capacity_warning" {
  name                = "alert-${var.name_prefix}-storage-capacity-warning"
  resource_group_name = var.resource_group_name
  scopes              = [var.storage_account_id]
  severity            = 2

  # UsedCapacity only emits a data point once an hour, and capacity growth from daily batch
  # ingestion is inherently a slow trend -- a short window would just chase that metric's own
  # emission cadence instead of giving a stable read, so this uses the longest window size
  # azurerm_monitor_metric_alert supports rather than the 5/15-minute windows the log-based
  # alerts above use for fast-moving failure signals.
  frequency   = "PT1H"
  window_size = "PT6H"

  criteria {
    metric_namespace = "Microsoft.Storage/storageAccounts"
    metric_name      = "UsedCapacity"
    aggregation      = "Average"
    operator         = "GreaterThan"
    threshold        = var.storage_capacity_alert_threshold_bytes
  }

  action {
    action_group_id = azurerm_monitor_action_group.data_alerts.id
  }

  description = "ADLS storage account used capacity exceeded ${var.storage_capacity_alert_threshold_bytes} bytes (averaged over a 6-hour window) -- a capacity-planning warning, not a failure alert; review the lifecycle management policy's tiering/retention settings or request a quota increase before the account approaches its practical ceiling."
  tags        = var.tags
}


# Unlike storage_capacity_warning above, which is a slow-moving capacity-planning signal,
# this watches the ADLS account's own Availability metric -- the platform-reported percentage
# of requests against the account that succeeded, net of client-side errors (bad requests,
# auth failures) the account isn't responsible for. A sustained dip below threshold means the
# account's own read/write success rate is degrading, which every daily ingestion job (ADF
# landing writes, Databricks Bronze/Silver/Gold reads+writes, Snowpipe's own reads off the
# account) depends on -- unlike the log-based alerts above, which only catch a *specific*
# operation going wrong (delete, pipeline run, job run), this is a blunter but faster backstop
# for the storage account itself misbehaving in a way none of those would individually flag.
resource "azurerm_monitor_metric_alert" "storage_availability_warning" {
  name                = "alert-${var.name_prefix}-storage-availability-warning"
  resource_group_name = var.resource_group_name
  scopes              = [var.storage_account_id]
  severity            = 1

  # A short window relative to storage_capacity_warning's 6-hour one above -- Availability
  # degrading is a near-real-time failure signal, not a slow trend, so this uses the shortest
  # window azurerm_monitor_metric_alert supports that still smooths over a single transient
  # blip rather than a sustained drop.
  frequency   = "PT5M"
  window_size = "PT15M"

  criteria {
    metric_namespace = "Microsoft.Storage/storageAccounts"
    metric_name      = "Availability"
    aggregation      = "Average"
    operator         = "LessThan"
    threshold        = var.storage_availability_alert_threshold_percent
  }

  action {
    action_group_id = azurerm_monitor_action_group.data_alerts.id
  }

  description = "ADLS storage account Availability averaged below ${var.storage_availability_alert_threshold_percent}% over a 15-minute window -- the account's own read/write success rate is degrading; check the Azure Storage service health status and the account's own firewall/VNet rules before assuming a downstream job is at fault."
  tags        = var.tags
}
