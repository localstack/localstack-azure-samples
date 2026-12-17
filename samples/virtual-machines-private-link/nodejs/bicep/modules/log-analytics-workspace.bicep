@description('The name of the Log Analytics workspace.')
param name string

@description('The Azure region of the Log Analytics workspace.')
param location string

@description('The number of days the workspace keeps its data.')
param retentionInDays int = 30

@description('The tags of the Log Analytics workspace.')
param tags object

// The workspace that receives the VMs' Syslog events, performance counters and heartbeats, billed by the GB ingested
resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: retentionInDays
  }
}

@description('The resource id of the Log Analytics workspace.')
output id string = workspace.id

@description('The name of the Log Analytics workspace.')
output name string = workspace.name

@description('The workspace id (customer id) that queries name.')
output customerId string = workspace.properties.customerId
