// Order fulfillment with Durable Functions on a Durable Task Scheduler: a storage account for the Functions host, a
// Durable Task Scheduler with its task hub, a Linux App Service plan, a Python function app with a system-assigned
// managed identity, and the Durable Task Data Contributor role for that identity on the scheduler.

@description('Specifies the prefix of the resource names.')
param prefix string = 'local'

@description('Specifies the suffix of the resource names.')
param suffix string = 'test'

@description('Specifies the location of the resources.')
param location string = resourceGroup().location

@description('Specifies the SKU of the App Service plan.')
param appServicePlanSku string = 'B1'

@description('Specifies the SKU of the Durable Task Scheduler.')
@allowed([
  'Consumption'
  'Dedicated'
])
param schedulerSku string = 'Consumption'

@description('Specifies the name of the task hub the function app keeps its orchestrations in.')
param taskHubName string = 'orders'

@description('Specifies the Python version of the function app.')
param pythonVersion string = '3.13'

@description('Specifies the tags of the resources.')
param tags object = {}

// Learn, "Azure built-in roles for Integration": Durable Task Data Contributor
var durableTaskDataContributorRoleId = '0ad04412-c4d5-4796-b79c-f76d14c8d402'
var storageAccountName = toLower('${prefix}storage${suffix}')

resource storageAccount 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageAccountName
  location: location
  tags: tags
  kind: 'StorageV2'
  sku: {
    name: 'Standard_LRS'
  }
  properties: {
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
  }
}

resource scheduler 'Microsoft.DurableTask/schedulers@2025-11-01' = {
  name: '${prefix}-scheduler-${suffix}'
  location: location
  tags: tags
  properties: {
    sku: {
      name: schedulerSku
    }
    ipAllowlist: [
      '0.0.0.0/0'
    ]
  }
}

resource taskHub 'Microsoft.DurableTask/schedulers/taskHubs@2025-11-01' = {
  parent: scheduler
  name: taskHubName
  properties: {}
}

resource appServicePlan 'Microsoft.Web/serverfarms@2024-04-01' = {
  name: '${prefix}-app-service-plan-${suffix}'
  location: location
  tags: tags
  kind: 'linux'
  sku: {
    name: appServicePlanSku
  }
  properties: {
    reserved: true
  }
}

resource functionApp 'Microsoft.Web/sites@2024-04-01' = {
  name: '${prefix}-functionapp-${suffix}'
  location: location
  tags: tags
  kind: 'functionapp,linux'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: appServicePlan.id
    httpsOnly: true
    siteConfig: {
      linuxFxVersion: 'PYTHON|${pythonVersion}'
      minTlsVersion: '1.2'
      appSettings: [
        {
          name: 'AzureWebJobsStorage'
          value: 'DefaultEndpointsProtocol=https;AccountName=${storageAccount.name};AccountKey=${storageAccount.listKeys().keys[0].value};EndpointSuffix=${environment().suffixes.storage}'
        }
        {
          name: 'FUNCTIONS_EXTENSION_VERSION'
          value: '~4'
        }
        {
          name: 'FUNCTIONS_WORKER_RUNTIME'
          value: 'python'
        }
        {
          name: 'SCM_DO_BUILD_DURING_DEPLOYMENT'
          value: 'true'
        }
        {
          name: 'DURABLE_TASK_SCHEDULER_CONNECTION_STRING'
          value: 'Endpoint=${scheduler.properties.endpoint};Authentication=ManagedIdentity'
        }
        {
          name: 'TASKHUB_NAME'
          value: taskHub.name
        }
      ]
    }
  }
}

resource roleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(scheduler.id, functionApp.id, durableTaskDataContributorRoleId)
  scope: scheduler
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', durableTaskDataContributorRoleId)
    principalId: functionApp.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

output functionAppName string = functionApp.name
output functionAppHostName string = functionApp.properties.defaultHostName
output schedulerName string = scheduler.name
output schedulerEndpoint string = scheduler.properties.endpoint
output taskHubName string = taskHub.name
output taskHubDashboardUrl string = taskHub.properties.dashboardUrl
