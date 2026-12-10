# The cluster and its default database, the only database an Azure Managed Redis cluster has. Clients connect over TLS
# (Encrypted). The Enterprise clustering policy serves every key on one endpoint, so a client that is not cluster-aware
# reaches all of them; the NoEviction policy refuses writes when the memory runs out rather than dropping keys.
resource "azurerm_managed_redis" "example" {
  name                      = var.name
  resource_group_name       = var.resource_group_name
  location                  = var.location
  sku_name                  = var.sku_name
  high_availability_enabled = var.high_availability_enabled
  public_network_access     = "Enabled"
  tags                      = var.tags

  default_database {
    access_keys_authentication_enabled = var.access_keys_authentication_enabled
    client_protocol                    = "Encrypted"
    clustering_policy                  = var.clustering_policy
    eviction_policy                    = var.eviction_policy
  }

  lifecycle {
    ignore_changes = [
      tags
    ]
  }
}

resource "azurerm_monitor_diagnostic_setting" "cluster" {
  name                       = var.diagnostic_setting_name
  target_resource_id         = azurerm_managed_redis.example.id
  log_analytics_workspace_id = var.log_analytics_workspace_id

  dynamic "enabled_metric" {
    for_each = toset(var.metric_categories)
    content {
      category = enabled_metric.value
    }
  }
}

# The logs go to the resource-specific table REDConnectionEvents rather than AzureDiagnostics
resource "azurerm_monitor_diagnostic_setting" "database" {
  name                           = var.diagnostic_setting_name
  target_resource_id             = azurerm_managed_redis.example.default_database[0].id
  log_analytics_workspace_id     = var.log_analytics_workspace_id
  log_analytics_destination_type = "Dedicated"

  dynamic "enabled_log" {
    for_each = toset(var.log_categories)
    content {
      category = enabled_log.value
    }
  }
}
