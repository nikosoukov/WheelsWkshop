// =============================================================================
// Writeback target option 2: Azure SQL Database Hyperscale (serverless) - illustrative, validate in DEV.
// Logical server with Microsoft Entra-only authentication (admin = an Entra GROUP), one Hyperscale serverless
// database sqldb_writeback with small vCores. Schema: the SAME dacpac as the Fabric SQL database
// (deploy/sql/deploy_sql.sh <ENV> --target sqldb_writeback, which adds /p:AllowIncompatiblePlatform=True).
//
// Auto-pause (checked on Microsoft Learn, Dec 2026): serverless auto-pause/auto-resume is GA in General Purpose and
// a PREVIEW feature in Hyperscale; Hyperscale minimum auto-pause delay = 60 minutes; when the property is omitted
// via CLI/PowerShell/REST the delay defaults to 60 minutes - so this template ALWAYS sets it explicitly.
// Default here = -1 (auto-pause OFF): no preview dependency and no resume delay (error 40613) during the live demo.
// https://learn.microsoft.com/azure/azure-sql/database/serverless-tier-auto-pause-resume
//
// Network (demo): public endpoint + "Allow Azure services and resources to access this server" (firewall rule
// 0.0.0.0) so Fabric Spark reaches the database. PRODUCTION: publicNetworkAccess = 'Disabled', a private endpoint
// in the Wheels hub VNet for on-network clients, and a Fabric MANAGED PRIVATE ENDPOINT (workspace settings ->
// network security) to Microsoft.Sql/servers (groupId 'sqlServer') approved on the server, so Fabric Spark reaches
// the database privately. Remove the AllowAllWindowsAzureIps rule then.
// =============================================================================

@description('Logical server name: globally unique, lowercase letters, digits and hyphens.')
@minLength(3)
@maxLength(63)
param serverName string

@description('Azure region, e.g. centralus.')
param location string = resourceGroup().location

@description('Database name (fixed name used by the kit).')
param databaseName string = 'sqldb_writeback'

@description('Display name of the Microsoft Entra GROUP that administers the server (login name of the Entra admin).')
param entraAdminGroupName string

@description('Object id of that Microsoft Entra group.')
param entraAdminGroupObjectId string

@description('Microsoft Entra tenant id.')
param tenantId string = subscription().tenantId

@description('Maximum vCores (serverless Hyperscale, Gen5). 2 = HS_S_Gen5_2.')
@allowed([2, 4, 6, 8])
param maxVcores int = 2

@description('Minimum vCores as a string (0.5 is the smallest value for small maximums - check the Hyperscale serverless resource limits).')
param minVcores string = '0.5'

@description('Auto-pause delay in minutes. -1 = disabled (default). Hyperscale serverless auto-pause is PREVIEW; minimum 60.')
param autoPauseDelayMinutes int = -1

@description('Create the firewall rule "Allow Azure services" (0.0.0.0). Demo only - see the network note above.')
param allowAzureServices bool = true

@description('Optional public IP to allow (presenter laptop / runner egress). Empty = none.')
param clientIpAddress string = ''

@description('Tags.')
param tags object = {
  workload: 'wheels-fuel-e2e-kit'
  purpose: 'writeback-demo'
  data: 'synthetic'
}

resource sqlServer 'Microsoft.Sql/servers@2023-08-01' = {
  name: serverName
  location: location
  tags: tags
  identity: {
    // Optional: grant this identity Directory Readers if a service principal must run CREATE USER ... FROM EXTERNAL PROVIDER.
    type: 'SystemAssigned'
  }
  properties: {
    version: '12.0'
    minimalTlsVersion: '1.2'
    publicNetworkAccess: 'Enabled'
    administrators: {
      administratorType: 'ActiveDirectory'
      azureADOnlyAuthentication: true
      login: entraAdminGroupName
      principalType: 'Group'
      sid: entraAdminGroupObjectId
      tenantId: tenantId
    }
  }
}

// Entra-only authentication as its own resource as well: on an EXISTING server the 'administrators' block cannot
// change azureADOnlyAuthentication, so re-deployments stay Entra-only through this child resource.
resource entraOnly 'Microsoft.Sql/servers/azureADOnlyAuthentications@2023-08-01' = {
  parent: sqlServer
  name: 'Default'
  properties: {
    azureADOnlyAuthentication: true
  }
}

resource allowAzure 'Microsoft.Sql/servers/firewallRules@2023-08-01' = if (allowAzureServices) {
  parent: sqlServer
  name: 'AllowAllWindowsAzureIps'
  properties: {
    startIpAddress: '0.0.0.0'
    endIpAddress: '0.0.0.0'
  }
}

resource clientIp 'Microsoft.Sql/servers/firewallRules@2023-08-01' = if (!empty(clientIpAddress)) {
  parent: sqlServer
  name: 'ClientIp'
  properties: {
    startIpAddress: clientIpAddress
    endIpAddress: clientIpAddress
  }
}

resource db 'Microsoft.Sql/servers/databases@2023-08-01' = {
  parent: sqlServer
  name: databaseName
  location: location
  tags: tags
  sku: {
    name: 'HS_S_Gen5'
    tier: 'Hyperscale'
    family: 'Gen5'
    capacity: maxVcores
  }
  properties: {
    minCapacity: json(minVcores)
    autoPauseDelay: autoPauseDelayMinutes
    highAvailabilityReplicaCount: 0
    requestedBackupStorageRedundancy: 'Local'
    zoneRedundant: false
    collation: 'SQL_Latin1_General_CP1_CI_AS'
  }
  dependsOn: [
    entraOnly
  ]
}

output serverFqdn string = sqlServer.properties.fullyQualifiedDomainName
output databaseName string = db.name
output serverPrincipalId string = sqlServer.identity.principalId
output autoPauseDelay int = autoPauseDelayMinutes
