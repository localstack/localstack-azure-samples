output "id" {
  description = "Specifies the resource id of the Azure Cosmos DB account."
  value       = azurerm_cosmosdb_account.example.id
}

output "name" {
  description = "Specifies the name of the Azure Cosmos DB account."
  value       = azurerm_cosmosdb_account.example.name
}

output "endpoint" {
  description = "Specifies the endpoint of the Azure Cosmos DB account."
  value       = azurerm_cosmosdb_account.example.endpoint
}

output "database_name" {
  description = "Specifies the name of the Cosmos DB for NoSQL database."
  value       = azurerm_cosmosdb_sql_database.example.name
}

output "container_name" {
  description = "Specifies the name of the container."
  value       = azurerm_cosmosdb_sql_container.example.name
}
