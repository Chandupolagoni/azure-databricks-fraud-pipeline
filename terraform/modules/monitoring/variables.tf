variable "name_prefix" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "location" {
  type = string
}

variable "storage_account_id" {
  description = "Resource ID of the ADLS Gen2 storage account (module.storage.storage_account_id) to attach blob-service audit logging to."
  type        = string
}

variable "databricks_workspace_id" {
  description = "Resource ID of the Databricks workspace (module.databricks.workspace_id) to attach workspace-level audit-log diagnostic settings to."
  type        = string
}

variable "key_vault_id" {
  description = "Resource ID of the Key Vault (module.key_vault.key_vault_id) to attach secret-access audit-log diagnostic settings to."
  type        = string
}

variable "log_retention_days" {
  description = "Days Log Analytics retains ingested audit logs. Financial-services audit trails typically require longer retention in prod than dev."
  type        = number
  default     = 90
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "mass_delete_alert_threshold" {
  description = "Number of successful StorageDelete operations against the ADLS account allowed within one evaluation window (see mass_delete_alert_window_minutes) before the mass-delete alert fires. Set lower in prod than dev, since prod raw/curated data is rarely deleted in bulk by legitimate jobs."
  type        = number
  default     = 50
}

variable "mass_delete_alert_window_minutes" {
  description = "Evaluation window, in minutes, the mass-delete alert's StorageDelete count is summed over."
  type        = number
  default     = 5
}

variable "alert_notification_emails" {
  description = "Email addresses to notify when a monitoring alert (e.g. mass blob delete) fires. Left empty by default and wired in at deploy time (e.g. via -var or a CI secret) rather than committed, since on-call distribution lists change independently of infrastructure code."
  type        = list(string)
  default     = []
}

variable "data_factory_id" {
  description = "Resource ID of the Data Factory (module.adf.data_factory_id) to attach pipeline/activity/trigger-run audit-log diagnostic settings to."
  type        = string
}

variable "adf_pipeline_failure_alert_threshold" {
  description = "Number of failed ADF pipeline runs allowed within one evaluation window (see adf_pipeline_failure_alert_window_minutes) before the pipeline-failure alert fires. Defaults to 0 so the first failure pages, unlike mass_delete_alert_threshold — a failed pipeline run is never expected in normal operation, in dev or prod."
  type        = number
  default     = 0
}

variable "adf_pipeline_failure_alert_window_minutes" {
  description = "Evaluation window, in minutes, the ADF pipeline-failure alert's failure count is summed over."
  type        = number
  default     = 15
}

variable "databricks_job_failure_alert_threshold" {
  description = "Number of failed Databricks job runs allowed within one evaluation window (see databricks_job_failure_alert_window_minutes) before the job-failure alert fires. Defaults to 0 so the first failure pages, matching adf_pipeline_failure_alert_threshold's reasoning — a failed scheduled job run is never expected in normal operation, in dev or prod."
  type        = number
  default     = 0
}

variable "databricks_job_failure_alert_window_minutes" {
  description = "Evaluation window, in minutes, the Databricks job-failure alert's failure count is summed over."
  type        = number
  default     = 15
}

variable "key_vault_access_denied_alert_threshold" {
  description = "Number of denied/failed Key Vault operations (AuditEvent, ResultType != \"Success\") allowed within one evaluation window (see key_vault_access_denied_alert_window_minutes) before the access-denied alert fires. Unlike adf_pipeline_failure_alert_threshold/databricks_job_failure_alert_threshold, this defaults to a small positive value rather than 0, since an occasional denied call (a redeployed app with a stale access policy, a typo'd secret name) is normal and not every occurrence should page."
  type        = number
  default     = 5
}

variable "key_vault_access_denied_alert_window_minutes" {
  description = "Evaluation window, in minutes, the Key Vault access-denied alert's denied-call count is summed over."
  type        = number
  default     = 15
}

variable "storage_capacity_alert_threshold_bytes" {
  description = "ADLS storage account UsedCapacity (bytes, averaged over a 6-hour window) above which the storage-capacity-warning alert fires. Defaults to 10 TiB as a starting capacity-planning ceiling -- unlike the other alert thresholds in this module, this one should be set from the environment's actual ingestion volume and retention/tiering expectations rather than left at the default in a real deployment."
  type        = number
  default     = 10995116277760 # 10 TiB
}

variable "storage_availability_alert_threshold_percent" {
  description = "ADLS storage account Availability metric (percent, averaged over a 15-minute window) below which the storage-availability-warning alert fires. Defaults to 99 -- Availability already excludes client-side errors the account isn't responsible for, so a sustained dip below this reflects the account's own read/write success rate degrading, unlike storage_capacity_alert_threshold_bytes above which is a planning signal rather than a failure one."
  type        = number
  default     = 99
}
