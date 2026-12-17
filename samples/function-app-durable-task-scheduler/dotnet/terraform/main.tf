# Order fulfillment with Durable Functions on a Durable Task Scheduler: a storage account for the Functions host, a
# Durable Task Scheduler with its task hub (azapi), a Linux App Service plan, a .NET isolated function app with a
# system-assigned managed identity, and the Durable Task Data Contributor role for that identity on the scheduler.

resource "azurerm_resource_group" "example" {
  name     = "${var.prefix}-rg"
  location = var.location
  tags     = var.tags
}

resource "azurerm_storage_account" "example" {
  name                     = lower("${var.prefix}storage${var.suffix}")
  resource_group_name      = azurerm_resource_group.example.name
  location                 = azurerm_resource_group.example.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  min_tls_version          = "TLS1_2"
  tags                     = var.tags
}

resource "azapi_resource" "scheduler" {
  type      = "Microsoft.DurableTask/schedulers@2025-11-01"
  name      = "${var.prefix}-scheduler-${var.suffix}"
  location  = azurerm_resource_group.example.location
  parent_id = azurerm_resource_group.example.id
  tags      = var.tags
  body = {
    properties = {
      sku         = { name = var.scheduler_sku }
      ipAllowlist = ["0.0.0.0/0"]
    }
  }
  response_export_values = ["properties.endpoint"]
}

resource "azapi_resource" "task_hub" {
  type                   = "Microsoft.DurableTask/schedulers/taskHubs@2025-11-01"
  name                   = var.task_hub_name
  parent_id              = azapi_resource.scheduler.id
  body                   = { properties = {} }
  response_export_values = ["properties.dashboardUrl"]
}

resource "azurerm_service_plan" "example" {
  name                = "${var.prefix}-app-service-plan-${var.suffix}"
  resource_group_name = azurerm_resource_group.example.name
  location            = azurerm_resource_group.example.location
  os_type             = "Linux"
  sku_name            = var.app_service_plan_sku
  tags                = var.tags
}

resource "azurerm_linux_function_app" "example" {
  name                       = "${var.prefix}-functionapp-${var.suffix}"
  resource_group_name        = azurerm_resource_group.example.name
  location                   = azurerm_resource_group.example.location
  service_plan_id            = azurerm_service_plan.example.id
  storage_account_name       = azurerm_storage_account.example.name
  storage_account_access_key = azurerm_storage_account.example.primary_access_key
  https_only                 = true
  tags                       = var.tags

  identity {
    type = "SystemAssigned"
  }

  site_config {
    application_stack {
      dotnet_version              = var.dotnet_version
      use_dotnet_isolated_runtime = true
    }
  }

  app_settings = {
    DURABLE_TASK_SCHEDULER_CONNECTION_STRING = "Endpoint=${azapi_resource.scheduler.output.properties.endpoint};Authentication=ManagedIdentity"
    TASKHUB_NAME                             = azapi_resource.task_hub.name
  }
}

resource "azurerm_role_assignment" "durable_task_data_contributor" {
  scope                = azapi_resource.scheduler.id
  role_definition_name = "Durable Task Data Contributor"
  principal_id         = azurerm_linux_function_app.example.identity[0].principal_id
  principal_type       = "ServicePrincipal"
}
