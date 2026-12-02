variable "name" {
  description = "(Required) Specifies the name of the Azure Cosmos DB for NoSQL account."
  type        = string
}

variable "resource_group_name" {
  description = "(Required) Specifies the name of the resource group."
  type        = string
}

variable "location" {
  description = "(Required) Specifies the location of the Azure Cosmos DB account."
  type        = string
}

variable "consistency_level" {
  description = "(Optional) Specifies the default consistency level of the Azure Cosmos DB account."
  type        = string
  default     = "Session"

  validation {
    condition     = contains(["BoundedStaleness", "Eventual", "Session", "Strong", "ConsistentPrefix"], var.consistency_level)
    error_message = "The consistency_level must be one of BoundedStaleness, Eventual, Session, Strong or ConsistentPrefix."
  }
}

variable "database_name" {
  description = "(Required) Specifies the name of the Cosmos DB for NoSQL database."
  type        = string
}

variable "container_name" {
  description = "(Required) Specifies the name of the container."
  type        = string
}

variable "partition_key_path" {
  description = "(Required) Specifies the partition key path of the container."
  type        = string
}

variable "container_throughput" {
  description = "(Optional) Specifies the throughput of the container, in request units per second."
  type        = number
  default     = 400
}

variable "log_analytics_workspace_id" {
  description = "(Required) Specifies the resource id of the Log Analytics workspace."
  type        = string
}

variable "diagnostic_setting_name" {
  description = "(Optional) Specifies the name of the diagnostic setting of the Azure Cosmos DB account."
  type        = string
  default     = "default"
}

variable "log_categories" {
  description = "(Optional) Specifies the log categories the diagnostic setting sends to the Log Analytics workspace: the requests of the web app (DataPlaneRequests) and the requests Azure Resource Manager sends to the account (ControlPlaneRequests)."
  type        = list(string)
  default     = ["DataPlaneRequests", "ControlPlaneRequests"]
}

variable "metric_categories" {
  description = "(Optional) Specifies the metric categories the diagnostic setting sends to the Log Analytics workspace."
  type        = list(string)
  default     = ["Requests"]
}

variable "tags" {
  description = "(Optional) Specifies the tags of the Azure Cosmos DB account."
  type        = map(any)
  default     = {}
}
