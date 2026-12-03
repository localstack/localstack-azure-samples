variable "managed_redis_id" {
  description = "(Required) Specifies the resource id of the Azure Managed Redis cluster whose default database the access policy is assigned on. Changing this forces a new resource to be created."
  type        = string
}

variable "object_id" {
  description = "(Required) Specifies the principal (object) id the access policy is assigned to. For a managed identity this is its principal id, never its client id. Changing this forces a new resource to be created."
  type        = string
}
