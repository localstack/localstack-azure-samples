output "resource_group_name" {
  value = local.resource_group_name
}

output "cosmosdb_account_name" {
  value = module.cosmosdb_mongodb.name
}

output "cosmosdb_document_endpoint" {
  value = module.cosmosdb_mongodb.endpoint
}

output "cosmosdb_database_name" {
  value = module.cosmosdb_mongodb.database_name
}

output "cosmosdb_collection_name" {
  value = module.cosmosdb_mongodb.collection_name
}

output "login_name" {
  value = var.login_name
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

output "log_analytics_name" {
  value = module.log_analytics_workspace.name
}

output "application_insights_name" {
  value = module.application_insights.name
}
