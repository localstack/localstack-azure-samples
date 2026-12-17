@description('The name of the data collection rule.')
param name string

@description('The Azure region of the data collection rule.')
param location string

@description('The data sources of the rule: its Syslog and performance counter sources.')
param dataSources object

@description('The resource id of the Log Analytics workspace the rule sends its data to.')
param workspaceId string

@description('The tags of the data collection rule.')
param tags object

// A rule for the Azure Monitor Agent on Linux VMs: the Syslog events and performance counters its data sources name flow
// to the workspace as the Microsoft-Syslog and Microsoft-Perf streams
resource dataCollectionRule 'Microsoft.Insights/dataCollectionRules@2023-03-11' = {
  name: name
  location: location
  tags: tags
  kind: 'Linux'
  properties: {
    description: 'Syslog events and performance counters of the sample\'s Linux VMs'
    dataSources: dataSources
    destinations: {
      logAnalytics: [
        {
          name: 'workspace'
          workspaceResourceId: workspaceId
        }
      ]
    }
    dataFlows: [
      {
        streams: [
          'Microsoft-Syslog'
          'Microsoft-Perf'
        ]
        destinations: [
          'workspace'
        ]
      }
    ]
  }
}

@description('The resource id of the data collection rule.')
output id string = dataCollectionRule.id
