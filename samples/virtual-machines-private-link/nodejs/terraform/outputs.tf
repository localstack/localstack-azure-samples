output "resource_group_name" {
  description = "The name of the resource group."
  value       = azurerm_resource_group.example.name
}

output "frontend_type" {
  description = "The variant that was deployed."
  value       = var.frontend_type
}

output "application_host" {
  description = "The name the application answers to on the client VM."
  value       = "${azurerm_private_dns_a_record.app.name}.${azurerm_private_dns_zone.example.name}"
}

output "private_endpoint_ip_address" {
  description = "The private IP address of the private endpoint in the consumer's network."
  value       = azurerm_private_endpoint.example.private_service_connection[0].private_ip_address
}

output "bastion_name" {
  description = "The name of the bastion host that reaches the client VM."
  value       = azurerm_bastion_host.example.name
}

output "log_analytics_workspace_name" {
  description = "The name of the Log Analytics workspace that receives the VMs' monitoring data."
  value       = azurerm_log_analytics_workspace.example.name
}

output "log_analytics_workspace_customer_id" {
  description = "The workspace id (customer id) of the Log Analytics workspace, which az monitor log-analytics query takes."
  value       = azurerm_log_analytics_workspace.example.workspace_id
}
