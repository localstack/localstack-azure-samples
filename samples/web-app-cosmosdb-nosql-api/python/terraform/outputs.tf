output "resource_group_name" {
  value = azurerm_resource_group.example.name
}

output "app_service_plan_name" {
  value = module.app_service_plan.name
}

output "web_app_name" {
  value = module.web_app.name
}

output "web_app_url" {
  value = module.web_app.default_hostname
}

output "cosmosdb_account_name" {
  value = module.cosmosdb.name
}

output "cosmosdb_endpoint" {
  value = module.cosmosdb.endpoint
}

output "cosmosdb_database_name" {
  value = module.cosmosdb.database_name
}

output "cosmosdb_container_name" {
  value = module.cosmosdb.container_name
}

output "principal_id" {
  description = "The principal id of the managed identity the web app reaches the Cosmos DB account with."
  value       = var.managed_identity_type == "UserAssigned" ? module.managed_identity[0].principal_id : module.web_app.principal_id
}

output "log_analytics_name" {
  value = module.log_analytics.name
}

output "application_insights_name" {
  value = module.application_insights.name
}
