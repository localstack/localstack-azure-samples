output "id" {
  description = "Specifies the resource id of the Azure Managed Redis cluster."
  value       = azurerm_managed_redis.example.id
}

output "name" {
  description = "Specifies the name of the Azure Managed Redis cluster."
  value       = azurerm_managed_redis.example.name
}

output "hostname" {
  description = "Specifies the host name of the Azure Managed Redis cluster."
  value       = azurerm_managed_redis.example.hostname
}

output "database_id" {
  description = "Specifies the resource id of the default database."
  value       = azurerm_managed_redis.example.default_database[0].id
}

output "port" {
  description = "Specifies the port of the default database: 10000 on Azure, a port of its own on the LocalStack emulator."
  value       = azurerm_managed_redis.example.default_database[0].port
}
