variable "environment" {
  description = "Deployment environment name (dev, staging, prod)"
  type        = string
}

variable "location" {
  description = "Azure region for all resources"
  type        = string
  default     = "eastus2"
}

variable "project_name" {
  description = "Short project name used as a naming prefix"
  type        = string
  default     = "fraudplatform"
}

variable "tags" {
  description = "Common resource tags"
  type        = map(string)
  default = {
    project     = "azure-databricks-fraud-pipeline"
    owner       = "data-engineering"
    cost_center = "risk-analytics"
  }
}

variable "adls_replication_type" {
  description = "ADLS Gen2 storage account replication type"
  type        = string
  default     = "ZRS"
}

variable "vnet_address_space" {
  description = "CIDR block for the platform VNet"
  type        = list(string)
  default     = ["10.20.0.0/16"]
}

variable "databricks_public_subnet_cidr" {
  type    = string
  default = "10.20.1.0/24"
}

variable "databricks_private_subnet_cidr" {
  type    = string
  default = "10.20.2.0/24"
}

variable "private_endpoint_subnet_cidr" {
  type    = string
  default = "10.20.3.0/24"
}

variable "databricks_sku" {
  description = "Databricks workspace SKU"
  type        = string
  default     = "premium"
}

variable "key_vault_sku" {
  type    = string
  default = "standard"
}

variable "allowed_ip_ranges" {
  description = "IP ranges allowed through storage/key vault firewalls (CI runners, corp VPN, etc.)"
  type        = list(string)
  default     = []
}

variable "snowflake_account" {
  description = "Snowflake account identifier, used only to tag/document the external stage config (no credentials stored here)"
  type        = string
  default     = "orgname-fraudplatform"
}

variable "raw_zone_cool_tier_after_days" {
  description = "Days since last modification before ADLS raw/ zone blobs move to Cool tier"
  type        = number
  default     = 30
}

variable "raw_zone_archive_after_days" {
  description = "Days since last modification before ADLS raw/ zone blobs move to Archive tier"
  type        = number
  default     = 90
}

variable "checkpoints_delete_after_days" {
  description = "Days since last modification before transient Structured Streaming checkpoint blobs are deleted"
  type        = number
  default     = 14
}

variable "log_analytics_retention_days" {
  description = "Days Log Analytics retains ADLS storage-account audit logs. Financial-services audit trails need longer retention in prod than dev."
  type        = number
  default     = 90
}

variable "mass_delete_alert_threshold" {
  description = "Number of successful StorageDelete operations against the ADLS account allowed per evaluation window before the mass-delete alert fires (modules/monitoring). Lower in prod than dev."
  type        = number
  default     = 50
}

variable "alert_notification_emails" {
  description = "Email addresses notified when a monitoring alert fires. Left empty here and supplied at deploy time, not committed."
  type        = list(string)
  default     = []
}

variable "adf_pipeline_failure_alert_threshold" {
  description = "Number of failed ADF pipeline runs allowed per evaluation window before the pipeline-failure alert fires (modules/monitoring). Defaults to 0 (first failure pages); dev loosens this since intentional test-pipeline failures are expected there."
  type        = number
  default     = 0
}

variable "adf_pipeline_failure_alert_window_minutes" {
  description = "Evaluation window, in minutes, the ADF pipeline-failure alert's failure count is summed over (modules/monitoring)."
  type        = number
  default     = 15
}

variable "databricks_job_failure_alert_threshold" {
  description = "Number of failed Databricks job runs allowed per evaluation window before the job-failure alert fires (modules/monitoring). Defaults to 0 (first failure pages), matching adf_pipeline_failure_alert_threshold's reasoning."
  type        = number
  default     = 0
}

variable "databricks_job_failure_alert_window_minutes" {
  description = "Evaluation window, in minutes, the Databricks job-failure alert's failure count is summed over (modules/monitoring)."
  type        = number
  default     = 15
}

variable "key_vault_access_denied_alert_threshold" {
  description = "Number of denied/failed Key Vault operations allowed per evaluation window before the access-denied alert fires (modules/monitoring). Defaults to 5, not 0 -- an occasional denied call during normal operation (a redeployed app with a stale access policy) shouldn't page on its own."
  type        = number
  default     = 5
}

variable "key_vault_access_denied_alert_window_minutes" {
  description = "Evaluation window, in minutes, the Key Vault access-denied alert's denied-call count is summed over (modules/monitoring)."
  type        = number
  default     = 15
}

variable "storage_capacity_alert_threshold_bytes" {
  description = "ADLS storage account UsedCapacity (bytes, averaged over a 6-hour window) above which the storage-capacity-warning alert fires (modules/monitoring). Defaults to 10 TiB; should be set from the environment's real ingestion volume and lifecycle-tiering expectations."
  type        = number
  default     = 10995116277760 # 10 TiB
}

variable "storage_availability_alert_threshold_percent" {
  description = "ADLS storage account Availability metric (percent, averaged over a 15-minute window) below which the storage-availability-warning alert fires (modules/monitoring). Defaults to 99 -- Availability already nets out client-side errors the account isn't responsible for (bad requests, auth failures), so a sustained dip below 99% over 15 minutes reflects the account's own read/write success rate degrading, which every daily ingestion job and Databricks/Snowflake read downstream depends on."
  type        = number
  default     = 99
}
