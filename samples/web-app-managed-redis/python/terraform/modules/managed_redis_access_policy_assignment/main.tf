# An Azure Managed Redis database authorizes a Microsoft Entra principal with an access policy assignment of the
# database, not with an Azure RBAC role assignment. The provider assigns the built-in default access policy, which
# grants every command on every key, and names the assignment itself.
resource "azurerm_managed_redis_access_policy_assignment" "assignment" {
  managed_redis_id = var.managed_redis_id
  object_id        = var.object_id
}
