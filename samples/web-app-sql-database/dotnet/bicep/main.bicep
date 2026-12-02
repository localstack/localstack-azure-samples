@description('Specifies the prefix for the name of the Azure resources.')
@minLength(2)
param prefix string = take(uniqueString(resourceGroup().id), 4)

@description('Specifies the suffix for the name of the Azure resources.')
@minLength(2)
param suffix string = take(uniqueString(resourceGroup().id), 4)

@description('Specifies the location for all resources.')
param location string = resourceGroup().location

@description('Specifies the tier name for the hosting plan.')
@allowed([
  'Basic'
  'Standard'
  'ElasticPremium'
  'Premium'
  'PremiumV2'
  'Premium0V3'
  'PremiumV3'
  'PremiumMV3'
  'Isolated'
  'IsolatedV2'
  'WorkflowStandard'
  'FlexConsumption'
])
param skuTier string = 'Standard'

@description('Specifies the SKU name for the hosting plan.')
@allowed([
  'B1'
  'B2'
  'B3'
  'S1'
  'S2'
  'S3'
  'EP1'
  'EP2'
  'EP3'
  'P1'
  'P2'
  'P3'
  'P1V2'
  'P2V2'
  'P3V2'
  'P0V3'
  'P1V3'
  'P2V3'
  'P3V3'
  'P1MV3'
  'P2MV3'
  'P3MV3'
  'P4MV3'
  'P5MV3'
  'I1'
  'I2'
  'I3'
  'I1V2'
  'I2V2'
  'I3V2'
  'I4V2'
  'I5V2'
  'I6V2'
  'WS1'
  'WS2'
  'WS3'
  'FC1'
])
param skuName string = 'S1'

@description('Specifies the kind of the hosting plan.')
@allowed([
  'app'
  'elastic'
  'functionapp'
  'windows'
  'linux'
])
param appServicePlanKind string = 'linux'

@description('Specifies whether the hosting plan is reserved.')
param reserved bool = true

@description('Specifies whether the hosting plan is zone redundant.')
param appServicePlanZoneRedundant bool = false

@description('Specifies the language runtime used by the Azure Web App.')
@allowed([
  'dotnet'
  'dotnet-isolated'
  'dotnetcore'
  'python'
  'java'
  'node'
  'powerShell'
  'custom'
])
param runtimeName string

@description('Specifies the target language version used by the Azure Web App.')
param runtimeVersion string

@description('Specifies the kind of the hosting plan.')
@allowed([
  'app'                                    // Windows Web app
  'app,linux'                              // Linux Web app
  'app,linux,container'                    // Linux Container Web app
  'hyperV'                                 // Windows Container Web App
  'app,container,windows'                  // Windows Container Web App
  'app,linux,kubernetes'                   // Linux Web App on ARC
  'app,linux,container,kubernetes'         // Linux Container Web App on ARC
  'functionapp'                            // Function Code App
  'functionapp,linux'                      // Linux Consumption Function app
  'functionapp,linux,container,kubernetes' // Function Container App on ARC
  'functionapp,linux,kubernetes'           // Function Code App on ARC
])
param webAppKind string = 'app,linux'

@description('Specifies whether HTTPS is enforced for the Azure Web App.')
param httpsOnly bool = false

@description('Specifies the minimum TLS version for the Azure Web App.')
@allowed([
  '1.0'
  '1.1'
  '1.2'
  '1.3'
])
param minTlsVersion string = '1.2'

@description('Specifies whether the public network access is enabled or disabled')
@allowed([
  'Enabled'
  'Disabled'
])
param publicNetworkAccess string = 'Enabled'

@description('Specifies the optional Git Repo URL.')
param repoUrl string = ''

@description('Specifies the tags to be applied to the resources.')
param tags object = {
  environment: 'test'
  iac: 'bicep'
}

@description('Specifies the administrator username of the SQL logical server.')
param administratorLogin string = 'sqladmin'

@description('Specifies the administrator password of the SQL logical server.')
@secure()
param administratorLoginPassword string = 'P@ssw0rd1234!'

@description('Conditional. The Azure Active Directory (AAD) administrator authentication. Required if no `administratorLogin` & `administratorLoginPassword` is provided.')
param administrators object?

@allowed([
  '1.0'
  '1.1'
  '1.2'
  '1.3'
])
@description('Specifies the optional Developmentminimal TLS versionDevelopment allowed for connections.')
param minimalTlsVersion string = '1.2'

@allowed([
  'Disabled'
  'Enabled'
])
@description('Specifies whether or not to optionally enable IPv6 support for this server.')
param isIPv6Enabled string = 'Disabled'

@description('Specifies the version of the SQL server to deploy.')
param version string = '12.0'

@description('Specifies whether to optionally restrict outbound network access for this server.')
@allowed([
  'Enabled'
  'Disabled'
])
param restrictOutboundNetworkAccess string?

@description('Specifies the name of the SQL Database.')
param sqlDatabaseName string = 'PlannerDB'

@description('Specifies the optional SKU for the database.')
param sku object = {
  name: 'Standard'
  tier: 'Standard'
  capacity: 10
}

@description('Specifies the optional time in minutes after which the database automatically pauses. A value of -1 disables automatic pausing.')
param autoPauseDelay int = -1

@description('Specifies the required Developmentavailability zoneDevelopment. A value of 1, 2, or 3 hardcodes the zone; -1 defines no zone. Note that these are logical availability zones within your Azure subscription. Refer to the Azure documentation for the mapping between physical and logical zones.')
@allowed([
  -1
  1
  2
  3
])
param availabilityZone int = -1

@description('Specifies the optional collation for the metadata catalog.')
param catalogCollation string = 'DATABASE_DEFAULT'

@description('Specifies the optional collation for the database.')
param collation string = 'SQL_Latin1_General_CP1_CI_AS'

@description('Specifies the optional mode used for database creation.')
param createMode
  | 'Default'
  | 'Copy'
  | 'OnlineSecondary'
  | 'PointInTimeRestore'
  | 'Recovery'
  | 'Restore'
  | 'RestoreExternalBackup'
  | 'RestoreExternalBackupSecondary'
  | 'RestoreLongTermRetentionBackup'
  | 'Secondary' = 'Default'

@description('Specifies the optional resource ID of the elastic pool containing this database.')
param elasticPoolResourceId string?

@description('Specifies the optional Client ID for cross-tenant per-database Customer-Managed Key (CMK) scenarios.')
@minLength(36)
@maxLength(36)
param federatedClientId string?

@description('Specifies the optional behavior when monthly free limits are exhausted for a free database.')
param freeLimitExhaustionBehavior 'AutoPause' | 'BillOverUsage'?

@description('Specifies the optional number of read-only secondary replicas associated with the database.')
param highAvailabilityReplicaCount int = 0

@description('Specifies whether or not this database is a Developmentledger databaseDevelopment. All tables will be ledger tables. Note: this value cannot be changed after database creation.')
param isLedgerOn bool = false

@description('Specifies the optional license type to apply for this database.')
param licenseType 'BasePrice' | 'LicenseIncluded'?

@description('Specifies the optional resource identifier of the long-term retention backup used for the create operation.')
param longTermRetentionBackupResourceId string?

@description('Specifies the optional Maintenance Configuration ID assigned to the database, which defines the period for maintenance updates.')
param maintenanceConfigurationId string?

@description('Specifies whether optional customer-controlled manual cutover is required during an Update Database operation to the Hyperscale tier.')
param manualCutover bool?

@description('Specifies the optional minimal capacity (vCores) that the database will always have allocated.')
param minCapacity string = '0'

@description('Specifies the optional trigger for a customer-controlled manual cutover during a wait state while a scaling operation is in progress.')
param performCutover bool?

@description('Specifies the optional type of enclave requested for the database, either Default or VBS enclaves.')
param preferredEnclaveType 'Default' | 'VBS'?

@description('Specifies the optional state of read-only routing.')
param readScale 'Enabled' | 'Disabled' = 'Disabled'

@description('Specifies the optional resource identifier of the recoverable database associated with the create operation.')
param recoverableDatabaseResourceId string?

@description('Specifies the optional resource identifier of the recovery point associated with the create operation.')
param recoveryServicesRecoveryPointResourceId string?

@description('Specifies the optional storage account type to be used for storing database backups.')
param requestedBackupStorageRedundancy 'Geo' | 'GeoZone' | 'Local' | 'Zone' = 'Local'

@description('Specifies the optional resource identifier of the restorable dropped database associated with the create operation.')
param restorableDroppedDatabaseResourceId string?

@description('Specifies the optional point in time (ISO8601 format) of the source database to restore when `createMode` is set to `Restore` or `PointInTimeRestore`.')
param restorePointInTime string?

@description('Specifies the optional name of the sample schema to apply when creating this database.')
param sampleName string = ''

@description('Specifies the optional secondary type of the database, if it is a secondary.')
param secondaryType 'Geo' | 'Named' | 'Standby'?

@description('Specifies the optional time the database was deleted when restoring a deleted database.')
param sourceDatabaseDeletionDate string?

@description('Specifies the optional resource identifier of the source database associated with the create operation.')
param sourceDatabaseResourceId string?

@description('Specifies the optional resource identifier of the source associated with the create operation of this database.')
param sourceResourceId string?

@description('Specifies whether or not the database uses free monthly limits. This is allowed for only one database per subscription.')
param useFreeLimit bool?

@description('Specifies whether or not this database is Developmentzone redundantDevelopment.')
param sqlDatabaseZoneRedundant bool = false

@description('Specifies the username for the SQL Database.')
param sqlDatabaseUsername string = 'testuser'

@description('Specifies the password for the SQL Database.')
@secure()
param sqlDatabasePassword string = 'TestP@ssw0rd123'

@description('Specifies the required name of the Server Firewall Rule.')
param sqlFirewallRuleName string = 'AllowAllIPs'

@description('Specifies the optional end IP address of the firewall rule. Must be in IPv4 format and greater than or equal to `startIpAddress`. Use \'0.0.0.0\' to allow all Azure-internal IP addresses.')
param endIpAddress string = '255.255.255.255'

@description('Specifies the optional start IP address of the firewall rule. Must be in IPv4 format. Use \'0.0.0.0\' to allow all Azure-internal IP addresses.')
param startIpAddress string = '0.0.0.0'

@description('Specifies the username for the application.')
param username string = 'paolo'

//
// Observability
//
@description('Specifies the name of the Azure Log Analytics resource.')
param logAnalyticsName string = ''

@description('Specifies the name of the Azure Application Insights resource.')
param applicationInsightsName string = ''

@description('Specifies the service tier of the workspace.')
@allowed(['Free','Standalone','PerNode','PerGB2018'])
param logAnalyticsSku string = 'PerGB2018'

@description('Specifies the workspace data retention in days.')
param logAnalyticsRetentionInDays int = 60

@description('Specifies the object id of the principal that runs the deployment, which deploy.sh resolves: the key vault gives it the Key Vault Certificates Officer role deploy.sh needs to create the certificate of the web app, and the Key Vault Secrets Officer role validate.sh needs to read the connection string secret. Empty skips its role assignments.')
param deployerPrincipalId string = ''

@description('Specifies the principal type of the deploying principal, which deploy.sh resolves.')
@allowed([
  'User'
  'ServicePrincipal'
  'Group'
])
param deployerPrincipalType string = 'User'

//********************************************
// Variables
//********************************************
var sqlServerName = '${prefix}-sqlserver-${suffix}'
var webAppName = '${prefix}-webapp-${suffix}'
var appServicePlanName = '${prefix}-app-service-plan-${suffix}'
var keyVaultName = '${prefix}-kv-${suffix}'
// The TLS certificate the web app serves HTTPS with on port 8443. Bicep cannot create a Key Vault
// certificate, so deploy.sh creates it under this name after the deployment.
var certificateName = '${prefix}-cert-${suffix}'
var sqlConnectionStringSecretName = '${prefix}-secret-${suffix}'
var sqlServerIdentityName = '${prefix}-tde-identity-${suffix}'
var webAppIdentityName = '${prefix}-webapp-identity-${suffix}'
var tdeKeyName = '${prefix}-tde-key-${suffix}'

//********************************************
// Modules and Resources
//********************************************
module workspace 'modules/log-analytics.bicep' = {
  name: 'workspace'
  params: {
    name: empty(logAnalyticsName) ? toLower('${prefix}-log-analytics-${suffix}') : logAnalyticsName
    location: location
    tags: tags
    sku: logAnalyticsSku
    retentionInDays: logAnalyticsRetentionInDays
  }
}

module applicationInsights 'modules/application-insights.bicep' = {
  name: 'applicationInsights'
  params: {
    name: empty(applicationInsightsName) ? toLower('${prefix}-insights-${suffix}') : applicationInsightsName
    location: location
    workspaceId: workspace.outputs.id
    tags: tags
  }
}

module sqlServerIdentity 'modules/managed-identity.bicep' = {
  name: 'sqlServerIdentity'
  params: {
    name: sqlServerIdentityName
    location: location
    tags: tags
  }
}

module webAppIdentity 'modules/managed-identity.bicep' = {
  name: 'webAppIdentity'
  params: {
    name: webAppIdentityName
    location: location
    tags: tags
  }
}

module sqlServer 'modules/sql-server.bicep' = {
  name: 'sqlServer'
  params: {
    name: sqlServerName
    location: location
    administratorLogin: administratorLogin
    administratorLoginPassword: administratorLoginPassword
    administrators: administrators
    minimalTlsVersion: minimalTlsVersion
    isIPv6Enabled: isIPv6Enabled
    version: version
    publicNetworkAccess: publicNetworkAccess
    restrictOutboundNetworkAccess: restrictOutboundNetworkAccess
    managedIdentityId: sqlServerIdentity.outputs.id
    firewallRuleName: sqlFirewallRuleName
    startIpAddress: startIpAddress
    endIpAddress: endIpAddress
    databaseName: sqlDatabaseName
    sku: sku
    autoPauseDelay: autoPauseDelay
    availabilityZone: availabilityZone
    catalogCollation: catalogCollation
    collation: collation
    createMode: createMode
    elasticPoolResourceId: elasticPoolResourceId
    federatedClientId: federatedClientId
    freeLimitExhaustionBehavior: freeLimitExhaustionBehavior
    highAvailabilityReplicaCount: highAvailabilityReplicaCount
    isLedgerOn: isLedgerOn
    licenseType: licenseType
    longTermRetentionBackupResourceId: longTermRetentionBackupResourceId
    maintenanceConfigurationId: maintenanceConfigurationId
    manualCutover: manualCutover
    minCapacity: minCapacity
    performCutover: performCutover
    preferredEnclaveType: preferredEnclaveType
    readScale: readScale
    recoverableDatabaseResourceId: recoverableDatabaseResourceId
    recoveryServicesRecoveryPointResourceId: recoveryServicesRecoveryPointResourceId
    requestedBackupStorageRedundancy: requestedBackupStorageRedundancy
    restorableDroppedDatabaseResourceId: restorableDroppedDatabaseResourceId
    restorePointInTime: restorePointInTime
    sampleName: sampleName
    secondaryType: secondaryType
    sourceDatabaseDeletionDate: sourceDatabaseDeletionDate
    sourceDatabaseResourceId: sourceDatabaseResourceId
    sourceResourceId: sourceResourceId
    useFreeLimit: useFreeLimit
    zoneRedundant: sqlDatabaseZoneRedundant
    workspaceId: workspace.outputs.id
    tags: tags
  }
}

module appServicePlan 'modules/app-service-plan.bicep' = {
  name: 'appServicePlan'
  params: {
    name: appServicePlanName
    location: location
    skuName: skuName
    skuTier: skuTier
    kind: appServicePlanKind
    reserved: reserved
    zoneRedundant: appServicePlanZoneRedundant
    maximumElasticWorkerCount: skuTier == 'FlexConsumption' ? 1 : 20
    workspaceId: workspace.outputs.id
    tags: tags
  }
}

module webApp 'modules/web-app.bicep' = {
  name: 'webApp'
  params: {
    name: webAppName
    location: location
    kind: webAppKind
    httpsOnly: httpsOnly
    runtimeName: runtimeName
    runtimeVersion: runtimeVersion
    minTlsVersion: minTlsVersion
    publicNetworkAccess: publicNetworkAccess
    repoUrl: repoUrl
    hostingPlanName: appServicePlan.outputs.name
    managedIdentityId: webAppIdentity.outputs.id
    workspaceId: workspace.outputs.id
    tags: tags
  }
}

// The vault comes after the two managed identities: its role assignments name both principals.
module keyVault 'modules/key-vault.bicep' = {
  name: 'keyVault'
  params: {
    name: keyVaultName
    location: location
    webAppIdentityPrincipalId: webAppIdentity.outputs.principalId
    sqlServerIdentityPrincipalId: sqlServerIdentity.outputs.principalId
    tdeKeyName: tdeKeyName
    sqlConnectionStringSecretName: sqlConnectionStringSecretName
    sqlServerFqdn: sqlServer.outputs.fullyQualifiedDomainName
    sqlDatabaseName: sqlServer.outputs.databaseName
    sqlDatabaseUsername: sqlDatabaseUsername
    sqlDatabasePassword: sqlDatabasePassword
    deployerPrincipalId: deployerPrincipalId
    deployerPrincipalType: deployerPrincipalType
    workspaceId: workspace.outputs.id
    tags: tags
  }
}

module transparentDataEncryption 'modules/transparent-data-encryption.bicep' = {
  name: 'transparentDataEncryption'
  params: {
    sqlServerName: sqlServer.outputs.name
    keyVaultName: keyVault.outputs.name
    keyName: keyVault.outputs.tdeKeyName
    keyUri: keyVault.outputs.tdeKeyUriWithVersion
  }
}

module webAppSettings 'modules/web-app-settings.bicep' = {
  name: 'webAppSettings'
  params: {
    webAppName: webApp.outputs.name
    keyVaultName: keyVault.outputs.name
    keyVaultUri: keyVault.outputs.vaultUri
    secretName: keyVault.outputs.sqlConnectionStringSecretName
    certificateName: certificateName
    username: username
    managedIdentityClientId: webAppIdentity.outputs.clientId
    applicationInsightsConnectionString: applicationInsights.outputs.connectionString
  }
}

//********************************************
// Outputs
//********************************************
output appServicePlanName string = appServicePlan.outputs.name
output webAppName string = webApp.outputs.name
output webAppUrl string = webApp.outputs.defaultHostName
output sqlServerName string = sqlServer.outputs.name
output sqlServerFqdn string = sqlServer.outputs.fullyQualifiedDomainName
output sqlDatabaseName string = sqlServer.outputs.databaseName
output keyVaultName string = keyVault.outputs.name
output keyVaultUrl string = keyVault.outputs.vaultUri
output certificateName string = certificateName
output sqlConnectionStringSecretUri string = keyVault.outputs.sqlConnectionStringSecretUri
output logAnalyticsName string = workspace.outputs.name
output applicationInsightsName string = applicationInsights.outputs.name
