variable "name" {
  description = "(Required) Specifies the name of the Azure Managed Redis cluster, which is the first label of its host name."
  type        = string
}

variable "resource_group_name" {
  description = "(Required) Specifies the name of the resource group."
  type        = string
}

variable "location" {
  description = "(Required) Specifies the location of the Azure Managed Redis cluster."
  type        = string
}

variable "sku_name" {
  description = "(Optional) Specifies the SKU of the cluster."
  type        = string
  default     = "Balanced_B0"
}

variable "high_availability_enabled" {
  description = "(Optional) Specifies whether the cluster replicates its data set across nodes."
  type        = bool
  default     = true
}

variable "access_keys_authentication_enabled" {
  description = "(Optional) Specifies whether clients may authenticate with the access keys of the database. false leaves Microsoft Entra ID as the only way in."
  type        = bool
  default     = false
}

variable "clustering_policy" {
  description = "(Optional) Specifies the clustering policy of the database: EnterpriseCluster serves every key on one endpoint, so a client that is not cluster-aware reaches all of them."
  type        = string
  default     = "EnterpriseCluster"

  validation {
    condition     = contains(["EnterpriseCluster", "OSSCluster"], var.clustering_policy)
    error_message = "The clustering_policy must be either EnterpriseCluster or OSSCluster."
  }
}

variable "eviction_policy" {
  description = "(Optional) Specifies the eviction policy of the database: NoEviction refuses writes when the memory runs out rather than dropping keys."
  type        = string
  default     = "NoEviction"

  validation {
    condition     = contains(["AllKeysLFU", "AllKeysLRU", "AllKeysRandom", "VolatileLRU", "VolatileLFU", "VolatileTTL", "VolatileRandom", "NoEviction"], var.eviction_policy)
    error_message = "The eviction_policy must be one of AllKeysLFU, AllKeysLRU, AllKeysRandom, VolatileLRU, VolatileLFU, VolatileTTL, VolatileRandom or NoEviction."
  }
}

variable "log_analytics_workspace_id" {
  description = "(Required) Specifies the resource id of the Log Analytics workspace."
  type        = string
}

variable "diagnostic_setting_name" {
  description = "(Optional) Specifies the name of the diagnostic settings of the cluster and of the database."
  type        = string
  default     = "default"
}

variable "metric_categories" {
  description = "(Optional) Specifies the metric categories the diagnostic setting of the cluster sends to the Log Analytics workspace."
  type        = list(string)
  default     = ["AllMetrics"]
}

variable "log_categories" {
  description = "(Optional) Specifies the log categories the diagnostic setting of the database sends to the Log Analytics workspace: the connections clients open and their authentications (ConnectionEvents)."
  type        = list(string)
  default     = ["ConnectionEvents"]
}

variable "tags" {
  description = "(Optional) Specifies the tags of the Azure Managed Redis cluster."
  type        = map(any)
  default     = {}
}
