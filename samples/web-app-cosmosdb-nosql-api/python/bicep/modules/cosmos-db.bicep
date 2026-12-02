//********************************************
// Parameters
//********************************************
@description('Specifies the name of the Azure Cosmos DB for NoSQL account.')
param name string

@description('Specifies the location of the Azure Cosmos DB account.')
param location string = resourceGroup().location

@description('Specifies the name of the Cosmos DB for NoSQL database.')
param databaseName string

@description('Specifies the name of the container.')
param containerName string

@description('Specifies the partition key path of the container.')
param partitionKeyPath string

@description('Specifies the throughput of the container, in request units per second.')
param throughput int = 400

@description('Specifies the resource id of the Log Analytics workspace.')
param workspaceId string

@description('Specifies the name of the diagnostic settings of the Azure Cosmos DB account.')
param diagnosticSettingsName string = 'default'

@description('Specifies the log categories that the diagnostic settings send to the Log Analytics workspace: the requests of the web app (DataPlaneRequests) and the requests Azure Resource Manager sends to the account (ControlPlaneRequests).')
param logCategories array = [
  'DataPlaneRequests'
  'ControlPlaneRequests'
]

@description('Specifies the metric categories that the diagnostic settings send to the Log Analytics workspace.')
param metricCategories array = [
  'Requests'
]

@description('Specifies the resource tags.')
param tags object

//********************************************
// Resources
//********************************************
resource account 'Microsoft.DocumentDB/databaseAccounts@2025-04-15' = {
  name: name
  location: location
  kind: 'GlobalDocumentDB'
  tags: tags
  properties: {
    databaseAccountOfferType: 'Standard'
    consistencyPolicy: {
      defaultConsistencyLevel: 'Session'
    }
    locations: [
      {
        locationName: location
        failoverPriority: 0
        isZoneRedundant: false
      }
    ]
  }
}

// Created after the diagnostic settings, so the ControlPlaneRequests log records the creation of the database and of
// the container
resource database 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases@2025-04-15' = {
  parent: account
  name: databaseName
  dependsOn: [
    diagnosticSettings
  ]
  properties: {
    resource: {
      id: databaseName
    }
  }
}

resource container 'Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers@2025-04-15' = {
  parent: database
  name: containerName
  properties: {
    resource: {
      id: containerName
      partitionKey: {
        paths: [
          partitionKeyPath
        ]
        kind: 'Hash'
      }
    }
    options: {
      throughput: throughput
    }
  }
}

// The logs go to resource-specific tables (CDBDataPlaneRequests, CDBControlPlaneRequests) rather than AzureDiagnostics
resource diagnosticSettings 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: diagnosticSettingsName
  scope: account
  properties: {
    workspaceId: workspaceId
    logAnalyticsDestinationType: 'Dedicated'
    logs: [
      for category in logCategories: {
        category: category
        enabled: true
      }
    ]
    metrics: [
      for category in metricCategories: {
        category: category
        enabled: true
      }
    ]
  }
}

//********************************************
// Outputs
//********************************************
output id string = account.id
output name string = account.name
output documentEndpoint string = account.properties.documentEndpoint
output databaseName string = database.name
output containerName string = container.name
