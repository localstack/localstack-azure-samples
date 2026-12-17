# Local Variables
locals {
  # The names the Azure CLI scripts of this sample give the same resources, so the scripts in ../scripts that validate
  # the deployment and query its telemetry, logs and metrics work on this deployment too
  resource_group_name       = "${var.prefix}-rg"
  web_app_name              = "${var.prefix}-webapp-redis-${var.suffix}"
  app_service_plan_name     = local.web_app_name
  redis_cluster_name        = local.web_app_name
  managed_identity_name     = "${var.prefix}-webapp-redis-identity-${var.suffix}"
  log_analytics_name        = "${var.prefix}-log-analytics-${var.suffix}"
  application_insights_name = "${var.prefix}-insights-${var.suffix}"
}

# Create a resource group
resource "azurerm_resource_group" "example" {
  name     = local.resource_group_name
  location = var.location
  tags     = var.tags
}

# Create the Log Analytics workspace that receives the logs and metrics of the resources and the telemetry of the web app
module "log_analytics" {
  source              = "./modules/log_analytics"
  name                = local.log_analytics_name
  resource_group_name = azurerm_resource_group.example.name
  location            = azurerm_resource_group.example.location
  tags                = var.tags
}

# Create the workspace-based Application Insights component that collects the web app's requests, dependencies, logs, exceptions, custom events and custom metrics
module "application_insights" {
  source              = "./modules/application_insights"
  name                = local.application_insights_name
  resource_group_name = azurerm_resource_group.example.name
  location            = azurerm_resource_group.example.location
  workspace_id        = module.log_analytics.id
  tags                = var.tags
}

# Create the Azure Managed Redis cluster, its default database, and the diagnostic settings of both. The web app
# authenticates with Microsoft Entra ID only: access keys authentication is disabled on the database.
module "managed_redis" {
  source                             = "./modules/managed_redis"
  name                               = local.redis_cluster_name
  resource_group_name                = azurerm_resource_group.example.name
  location                           = azurerm_resource_group.example.location
  sku_name                           = var.redis_sku_name
  access_keys_authentication_enabled = false
  log_analytics_workspace_id         = module.log_analytics.id
  diagnostic_setting_name            = var.diagnostic_settings_name
  tags                               = var.tags
}

# Conditionally create a user-assigned identity for the web app
module "managed_identity" {
  source              = "./modules/managed_identity"
  count               = var.managed_identity_type == "UserAssigned" ? 1 : 0
  name                = local.managed_identity_name
  resource_group_name = azurerm_resource_group.example.name
  location            = azurerm_resource_group.example.location
  tags                = var.tags
}

# Create the App Service plan and its diagnostic setting
module "app_service_plan" {
  source                     = "./modules/app_service_plan"
  name                       = local.app_service_plan_name
  resource_group_name        = azurerm_resource_group.example.name
  location                   = azurerm_resource_group.example.location
  sku_name                   = var.sku_name
  os_type                    = var.os_type
  zone_balancing_enabled     = var.zone_balancing_enabled
  log_analytics_workspace_id = module.log_analytics.id
  diagnostic_setting_name    = var.diagnostic_settings_name
  metric_categories          = var.metric_categories
  tags                       = var.tags
}

# Create the web app and its diagnostic setting. The package holds the source code, so the deployment builds it. The
# web app reaches the Azure Managed Redis database with DefaultAzureCredential as its managed identity, so no key is set
# anywhere: for a user-assigned identity, AZURE_CLIENT_ID tells DefaultAzureCredential which identity to use.
module "web_app" {
  source                        = "./modules/web_app"
  name                          = local.web_app_name
  resource_group_name           = azurerm_resource_group.example.name
  location                      = azurerm_resource_group.example.location
  service_plan_id               = module.app_service_plan.id
  https_only                    = var.https_only
  public_network_access_enabled = var.webapp_public_network_access_enabled
  always_on                     = var.always_on
  http2_enabled                 = var.http2_enabled
  minimum_tls_version           = var.minimum_tls_version
  python_version                = var.python_version
  identity_type                 = var.managed_identity_type
  identity_ids                  = var.managed_identity_type == "UserAssigned" ? [module.managed_identity[0].id] : []
  log_analytics_workspace_id    = module.log_analytics.id
  diagnostic_setting_name       = var.diagnostic_settings_name
  log_categories                = var.log_categories
  metric_categories             = var.metric_categories
  tags                          = var.tags

  app_settings = merge(
    {
      SCM_DO_BUILD_DURING_DEPLOYMENT        = "true"
      ENABLE_ORYX_BUILD                     = "true"
      AZURE_REDIS_HOST                      = module.managed_redis.hostname
      AZURE_REDIS_PORT                      = tostring(module.managed_redis.port)
      APPLICATIONINSIGHTS_CONNECTION_STRING = module.application_insights.connection_string
    },
    var.managed_identity_type == "UserAssigned" ? { AZURE_CLIENT_ID = module.managed_identity[0].client_id } : {}
  )
}

# Assign the default access policy of the database to the identity of the web app. An Azure Managed Redis database
# authorizes a Microsoft Entra principal with an access policy assignment of the database, not with an Azure RBAC role
# assignment. The system-assigned identity exists only once the web app does, so the policy is assigned after the web
# app is created.
module "redis_access_policy_assignment" {
  source           = "./modules/managed_redis_access_policy_assignment"
  managed_redis_id = module.managed_redis.id
  object_id        = var.managed_identity_type == "UserAssigned" ? module.managed_identity[0].principal_id : module.web_app.principal_id
}
