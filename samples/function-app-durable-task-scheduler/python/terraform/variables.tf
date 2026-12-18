variable "prefix" {
  description = "Specifies the prefix of the resource names."
  type        = string
  default     = "local"
}

variable "suffix" {
  description = "Specifies the suffix of the resource names."
  type        = string
  default     = "test"
}

variable "location" {
  description = "Specifies the location of the resources."
  type        = string
  default     = "westeurope"
}

variable "app_service_plan_sku" {
  description = "Specifies the SKU of the App Service plan."
  type        = string
  default     = "B1"
}

variable "scheduler_sku" {
  description = "Specifies the SKU of the Durable Task Scheduler: Consumption or Dedicated."
  type        = string
  default     = "Consumption"
}

variable "task_hub_name" {
  description = "Specifies the name of the task hub the function app keeps its orchestrations in."
  type        = string
  default     = "orders"
}

variable "python_version" {
  description = "Specifies the Python version of the function app."
  type        = string
  default     = "3.13"
}

variable "tags" {
  description = "Specifies the tags of the resources."
  type        = map(string)
  default     = {}
}
