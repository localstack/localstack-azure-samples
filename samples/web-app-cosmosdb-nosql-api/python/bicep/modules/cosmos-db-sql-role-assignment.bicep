//********************************************
// Parameters
//********************************************
@description('Specifies the name of the Azure Cosmos DB for NoSQL account the role is assigned on.')
param cosmosDbAccountName string

@description('Specifies the id of the SQL role definition to assign: 00000000-0000-0000-0000-000000000001 for Cosmos DB Built-in Data Reader, 00000000-0000-0000-0000-000000000002 for Cosmos DB Built-in Data Contributor.')
param roleDefinitionId string

@description('Specifies the principal (object) id the role is assigned to. For a managed identity, this is its principal id, never its client id.')
param principalId string

//********************************************
// Resources
//********************************************
resource account 'Microsoft.DocumentDB/databaseAccounts@2025-04-15' existing = {
  name: cosmosDbAccountName
}

resource roleDefinition 'Microsoft.DocumentDB/databaseAccounts/sqlRoleDefinitions@2025-04-15' existing = {
  parent: account
  name: roleDefinitionId
}

// A Cosmos DB data role is assigned with a SQL role assignment of the account, not with an Azure RBAC role assignment.
// The name is derived from the account, the principal and the role, so a second deployment updates the same
// assignment instead of creating a duplicate. The scope is the whole account: every database and container in it.
resource roleAssignment 'Microsoft.DocumentDB/databaseAccounts/sqlRoleAssignments@2025-04-15' = {
  parent: account
  name: guid(account.id, principalId, roleDefinition.id)
  properties: {
    roleDefinitionId: roleDefinition.id
    principalId: principalId
    scope: account.id
  }
}

//********************************************
// Outputs
//********************************************
output id string = roleAssignment.id
output name string = roleAssignment.name
