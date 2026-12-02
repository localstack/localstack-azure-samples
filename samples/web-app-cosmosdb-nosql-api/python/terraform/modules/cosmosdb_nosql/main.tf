resource "azurerm_cosmosdb_account" "example" {
  name                       = var.name
  resource_group_name        = var.resource_group_name
  location                   = var.location
  offer_type                 = "Standard"
  kind                       = "GlobalDocumentDB"
  automatic_failover_enabled = false
  tags                       = var.tags

  consistency_policy {
    consistency_level = var.consistency_level
  }

  geo_location {
    location          = var.location
    failover_priority = 0
  }

  lifecycle {
    ignore_changes = [
      tags
    ]
  }
}

# Created after the diagnostic setting, so the ControlPlaneRequests log records the creation of the database and of the
# container
resource "azurerm_cosmosdb_sql_database" "example" {
  name                = var.database_name
  resource_group_name = var.resource_group_name
  account_name        = azurerm_cosmosdb_account.example.name

  depends_on = [
    azurerm_monitor_diagnostic_setting.example
  ]
}

resource "azurerm_cosmosdb_sql_container" "example" {
  name                = var.container_name
  resource_group_name = var.resource_group_name
  account_name        = azurerm_cosmosdb_account.example.name
  database_name       = azurerm_cosmosdb_sql_database.example.name
  partition_key_paths = [var.partition_key_path]
  throughput          = var.container_throughput
}

# The logs go to resource-specific tables (CDBDataPlaneRequests, CDBControlPlaneRequests) rather than AzureDiagnostics
resource "azurerm_monitor_diagnostic_setting" "example" {
  name                           = var.diagnostic_setting_name
  target_resource_id             = azurerm_cosmosdb_account.example.id
  log_analytics_workspace_id     = var.log_analytics_workspace_id
  log_analytics_destination_type = "Dedicated"

  dynamic "enabled_log" {
    for_each = toset(var.log_categories)
    content {
      category = enabled_log.value
    }
  }

  dynamic "enabled_metric" {
    for_each = toset(var.metric_categories)
    content {
      category = enabled_metric.value
    }
  }
}
