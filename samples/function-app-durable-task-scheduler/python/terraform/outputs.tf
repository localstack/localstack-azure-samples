output "resource_group_name" {
  value = azurerm_resource_group.example.name
}

output "function_app_name" {
  value = azurerm_linux_function_app.example.name
}

output "function_app_host_name" {
  value = azurerm_linux_function_app.example.default_hostname
}

output "scheduler_name" {
  value = azapi_resource.scheduler.name
}

output "scheduler_endpoint" {
  value = azapi_resource.scheduler.output.properties.endpoint
}

output "task_hub_dashboard_url" {
  value = azapi_resource.task_hub.output.properties.dashboardUrl
}
