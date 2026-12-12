param location string = resourceGroup().location
param environmentName string = 'dev'
param prefix string = 'c2a'

@description('Enable broker-side duplicate detection on the queues (MessageId = correlation ID). Cannot be changed on an existing queue; recreate the queues to switch it on.')
param enableDuplicateDetection bool = true

@description('Provision Azure Communication Services with an Azure-managed email domain for the notification function.')
param deployEmail bool = true

@description('Optional MySQL connection string for the timer-triggered functions. Leave empty if the database is not reachable from Azure; the timers then log and skip.')
@secure()
param databaseConnectionString string = ''

var suffix = uniqueString(resourceGroup().id)
var sbName = 'sb-${prefix}-${environmentName}-${suffix}'
var storageName = toLower('st${prefix}${environmentName}${suffix}')
var funcName = 'func-${prefix}-${environmentName}-${suffix}'
var kvName = 'kv-${prefix}-${environmentName}-${suffix}'
var queueNames = [
  'approval-notifications'
  'workflow-events'
]

// ---------------------------------------------------------------------------
// Messaging
// ---------------------------------------------------------------------------
resource serviceBus 'Microsoft.ServiceBus/namespaces@2022-10-01-preview' = {
  name: sbName
  location: location
  sku: {
    name: 'Standard'
    tier: 'Standard'
  }
}

resource queues 'Microsoft.ServiceBus/namespaces/queues@2022-10-01-preview' = [for queueName in queueNames: {
  parent: serviceBus
  name: queueName
  properties: {
    maxDeliveryCount: 5
    lockDuration: 'PT30S'
    deadLetteringOnMessageExpiration: true
    requiresDuplicateDetection: enableDuplicateDetection
    duplicateDetectionHistoryTimeWindow: 'PT10M'
  }
}]

// Least-privilege SAS rule for the API (Send) and the Function App (Listen + Send for follow-up messages),
// instead of handing out RootManageSharedAccessKey.
resource appAccessRule 'Microsoft.ServiceBus/namespaces/AuthorizationRules@2022-10-01-preview' = {
  parent: serviceBus
  name: 'click2approve-app'
  properties: {
    rights: [
      'Listen'
      'Send'
    ]
  }
}

// ---------------------------------------------------------------------------
// Storage (Functions runtime + user files)
// ---------------------------------------------------------------------------
resource storage 'Microsoft.Storage/storageAccounts@2023-01-01' = {
  name: storageName
  location: location
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    accessTier: 'Hot'
    supportsHttpsTrafficOnly: true
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
  }
}

resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2023-01-01' = {
  parent: storage
  name: 'default'
  properties: {
    deleteRetentionPolicy: {
      enabled: true
      days: 7
    }
  }
}

resource userFilesContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-01-01' = {
  parent: blobService
  name: 'user-files'
  properties: {
    publicAccess: 'None'
  }
}

var storageConnectionString = 'DefaultEndpointsProtocol=https;AccountName=${storage.name};AccountKey=${storage.listKeys().keys[0].value};EndpointSuffix=${environment().suffixes.storage}'

// ---------------------------------------------------------------------------
// Observability
// ---------------------------------------------------------------------------
resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2022-10-01' = {
  name: 'log-${prefix}-${environmentName}-${suffix}'
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
  }
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-${prefix}-${environmentName}-${suffix}'
  location: location
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logAnalytics.id
  }
}

// ---------------------------------------------------------------------------
// Email (Azure Communication Services, Azure-managed domain)
// ---------------------------------------------------------------------------
resource emailService 'Microsoft.Communication/emailServices@2023-04-01' = if (deployEmail) {
  name: 'ecs-${prefix}-${environmentName}-${suffix}'
  location: 'global'
  properties: {
    dataLocation: 'Europe'
  }
}

resource emailDomain 'Microsoft.Communication/emailServices/domains@2023-04-01' = if (deployEmail) {
  parent: emailService
  name: 'AzureManagedDomain'
  location: 'global'
  properties: {
    domainManagement: 'AzureManaged'
    userEngagementTracking: 'Disabled'
  }
}

resource communicationService 'Microsoft.Communication/communicationServices@2023-04-01' = if (deployEmail) {
  name: 'acs-${prefix}-${environmentName}-${suffix}'
  location: 'global'
  properties: {
    dataLocation: 'Europe'
    linkedDomains: [
      emailDomain.id
    ]
  }
}

var emailConnectionString = deployEmail ? communicationService!.listKeys().primaryConnectionString : ''
var emailFromAddress = deployEmail ? 'DoNotReply@${emailDomain!.properties.mailFromSenderDomain}' : 'no-reply@example.com'

// ---------------------------------------------------------------------------
// Function App (Consumption plan, .NET 8 isolated)
// ---------------------------------------------------------------------------
resource functionPlan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: 'asp-${prefix}-${environmentName}-${suffix}'
  location: location
  sku: {
    name: 'Y1'
    tier: 'Dynamic'
  }
  kind: 'functionapp'
}

var baseAppSettings = [
  {
    name: 'FUNCTIONS_WORKER_RUNTIME'
    value: 'dotnet-isolated'
  }
  {
    name: 'FUNCTIONS_EXTENSION_VERSION'
    value: '~4'
  }
  {
    name: 'AzureWebJobsStorage'
    value: storageConnectionString
  }
  // Required for the Windows Consumption plan (content share for the app files).
  {
    name: 'WEBSITE_CONTENTAZUREFILECONNECTIONSTRING'
    value: storageConnectionString
  }
  {
    name: 'WEBSITE_CONTENTSHARE'
    value: toLower(funcName)
  }
  {
    name: 'APPLICATIONINSIGHTS_CONNECTION_STRING'
    value: appInsights.properties.ConnectionString
  }
  {
    name: 'ServiceBusConnection'
    value: appAccessRule.listKeys().primaryConnectionString
  }
  {
    name: 'Email__ConnectionString'
    value: emailConnectionString
  }
  {
    name: 'Email__FromAddress'
    value: emailFromAddress
  }
  {
    // Retry with back-off: failed messages are rescheduled with growing delays (30 s, 1, 2, 4, 8, 10 min ...)
    // instead of being redelivered immediately; the e-mail SDK then does not retry by itself.
    name: 'Reliability__RetryBackoff__Enabled'
    value: 'true'
  }
]

var databaseAppSettings = empty(databaseConnectionString) ? [] : [
  {
    name: 'ConnectionStrings__Default'
    value: databaseConnectionString
  }
]

resource functionApp 'Microsoft.Web/sites@2023-12-01' = {
  name: funcName
  location: location
  kind: 'functionapp'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    httpsOnly: true
    serverFarmId: functionPlan.id
    siteConfig: {
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      netFrameworkVersion: 'v8.0'
      use32BitWorkerProcess: false
      appSettings: concat(baseAppSettings, databaseAppSettings)
    }
  }
  dependsOn: [
    queues
  ]
}

// ---------------------------------------------------------------------------
// Secrets store (secrets are not yet moved here; see thesis recommendations)
// ---------------------------------------------------------------------------
resource keyVault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: kvName
  location: location
  properties: {
    tenantId: tenant().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true
    enabledForTemplateDeployment: true
    softDeleteRetentionInDays: 7
  }
}

output serviceBusNamespace string = serviceBus.name
output serviceBusAuthorizationRule string = appAccessRule.name
output storageAccount string = storage.name
output functionAppName string = functionApp.name
output appInsightsName string = appInsights.name
output communicationServiceName string = deployEmail ? communicationService!.name : ''
output emailFromAddress string = emailFromAddress
output keyVaultName string = keyVault.name
