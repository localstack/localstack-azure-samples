//********************************************
// Parameters
//********************************************
@description('Specifies the name of the Azure Managed Redis cluster, which is the first label of its host name.')
param name string

@description('Specifies the location of the Azure Managed Redis cluster.')
param location string = resourceGroup().location

@description('Specifies the SKU of the cluster.')
@allowed([
  'Balanced_B0'
  'Balanced_B1'
  'Balanced_B3'
  'Balanced_B5'
  'MemoryOptimized_M10'
  'ComputeOptimized_X3'
])
param skuName string = 'Balanced_B0'

@description('Specifies the minimum TLS version clients must use.')
@allowed([
  '1.2'
])
param minimumTlsVersion string = '1.2'

@description('Specifies whether the cluster replicates its data set across nodes.')
@allowed([
  'Enabled'
  'Disabled'
])
param highAvailability string = 'Enabled'

@description('Specifies the clustering policy of the database: EnterpriseCluster serves every key on one endpoint, so a client that is not cluster-aware reaches all of them.')
@allowed([
  'EnterpriseCluster'
  'OSSCluster'
])
param clusteringPolicy string = 'EnterpriseCluster'

@description('Specifies the eviction policy of the database: NoEviction refuses writes when the memory runs out rather than dropping keys.')
@allowed([
  'AllKeysLFU'
  'AllKeysLRU'
  'AllKeysRandom'
  'VolatileLRU'
  'VolatileLFU'
  'VolatileTTL'
  'VolatileRandom'
  'NoEviction'
])
param evictionPolicy string = 'NoEviction'

@description('Specifies whether clients may authenticate with the access keys of the database. Disabled leaves Microsoft Entra ID as the only way in.')
@allowed([
  'Enabled'
  'Disabled'
])
param accessKeysAuthentication string = 'Disabled'

@description('Specifies the resource id of the Log Analytics workspace.')
param workspaceId string

@description('Specifies the name of the diagnostic settings of the cluster and of the database.')
param diagnosticSettingsName string = 'default'

@description('Specifies the metric categories that the diagnostic settings of the cluster send to the Log Analytics workspace.')
param metricCategories array = [
  'AllMetrics'
]

@description('Specifies the log categories that the diagnostic settings of the database send to the Log Analytics workspace: the connections clients open and their authentications (ConnectionEvents).')
param logCategories array = [
  'ConnectionEvents'
]

@description('Specifies the resource tags.')
param tags object

//********************************************
// Resources
//********************************************
resource cluster 'Microsoft.Cache/redisEnterprise@2026-09-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: skuName
  }
  properties: {
    // A create must state it since api-version 2025-07-01
    publicNetworkAccess: 'Enabled'
    minimumTlsVersion: minimumTlsVersion
    highAvailability: highAvailability
  }
}

// The only database an Azure Managed Redis cluster has, which must be named default. Clients connect over TLS
// (Encrypted) on port 10000, Azure's port for every database.
resource database 'Microsoft.Cache/redisEnterprise/databases@2026-09-01' = {
  parent: cluster
  name: 'default'
  properties: {
    clientProtocol: 'Encrypted'
    clusteringPolicy: clusteringPolicy
    evictionPolicy: evictionPolicy
    port: 10000
    accessKeysAuthentication: accessKeysAuthentication
  }
}

resource clusterDiagnosticSettings 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: diagnosticSettingsName
  scope: cluster
  properties: {
    workspaceId: workspaceId
    metrics: [
      for category in metricCategories: {
        category: category
        enabled: true
      }
    ]
  }
}

// The logs go to the resource-specific table REDConnectionEvents rather than AzureDiagnostics
resource databaseDiagnosticSettings 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: diagnosticSettingsName
  scope: database
  properties: {
    workspaceId: workspaceId
    logAnalyticsDestinationType: 'Dedicated'
    logs: [
      for category in logCategories: {
        category: category
        enabled: true
      }
    ]
  }
}

//********************************************
// Outputs
//********************************************
output id string = cluster.id
output name string = cluster.name
output hostName string = cluster.properties.hostName
output databaseId string = database.id
output databaseName string = database.name
// Azure serves every database on port 10000, the LocalStack emulator on a port of its own: read it back
output port int = database.properties.port
