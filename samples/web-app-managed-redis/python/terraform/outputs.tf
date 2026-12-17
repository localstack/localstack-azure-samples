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

output "redis_cluster_name" {
  value = module.managed_redis.name
}

output "redis_hostname" {
  value = module.managed_redis.hostname
}

output "redis_port" {
  value = module.managed_redis.port
}

output "principal_id" {
  description = "The principal id of the managed identity the web app reaches the Azure Managed Redis database with."
  value       = var.managed_identity_type == "UserAssigned" ? module.managed_identity[0].principal_id : module.web_app.principal_id
}

output "log_analytics_name" {
  value = module.log_analytics.name
}

output "application_insights_name" {
  value = module.application_insights.name
}
