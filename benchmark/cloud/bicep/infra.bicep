// Shared infrastructure of the cloud test. Both architectures run on the same App Service plan size
// and the same MySQL size (one architecture at a time); the hybrid adds Service Bus Standard and a
// Function App on the Consumption plan, configured like the hybrid design
// (click2approve-hybrid/infra/bicep/main.bicep). The API web app is (re)configured per repetition by
// webapp.bicep, the e-mail mock by mock.bicep, the k6 load generator by loadgen.bicep.
param location string = resourceGroup().location

param dbAdminLogin string = 'c2aadmin'

@secure()
param dbAdminPassword string

@description('Same major version as the local benchmark (mysql:8.4).')
param mysqlVersion string = '8.4'

@description('General Purpose (not burstable): no CPU credits, so later repetitions are not slower than earlier ones.')
param mysqlSkuName string = 'Standard_D2ads_v5'

@description('64 GB gives 492 pre-provisioned IOPS (300 + 3/GB) without paying per I/O.')
param mysqlStorageGb int = 64

@description('2 vCPU, like the local 2-CPU limit of the API container.')
param apiPlanSku string = 'P1v3'

@description('Log Analytics ingestion cap per day (GB); bounds the telemetry cost.')
param logDailyCapGb string = '0.2'

@description('Reliability:RetryBackoff:Enabled in the Functions (true only for hybridrp).')
param retryBackoff bool = false

var suffix = uniqueString(resourceGroup().id)
var functionAppName = 'func-c2a-${suffix}'
var mockFqdn = 'c2a-mock-${suffix}.${location}.azurecontainer.io'
var emailConnectionString = 'endpoint=http://${mockFqdn}:8080/;accesskey=YmVuY2htYXJr'
var queueNames = [
  'approval-notifications'
  'workflow-events'
]

// ── Storage: Functions runtime + a file share the load generator writes its results to ──────────
resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: 'stc2a${suffix}'
  location: location
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  properties: {
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    allowBlobPublicAccess: false
  }
}

resource fileService 'Microsoft.Storage/storageAccounts/fileServices@2023-05-01' = {
  parent: storage
  name: 'default'
}

resource resultsShare 'Microsoft.Storage/storageAccounts/fileServices/shares@2023-05-01' = {
  parent: fileService
  name: 'results'
  properties: {
    shareQuota: 5
  }
}

var storageConnectionString = 'DefaultEndpointsProtocol=https;AccountName=${storage.name};AccountKey=${storage.listKeys().keys[0].value};EndpointSuffix=${environment().suffixes.storage}'

// ── Observability (Functions only; the APIs run without Application Insights, as locally) ────────
resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-c2a-${suffix}'
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
    workspaceCapping: {
      dailyQuotaGb: json(logDailyCapGb)
    }
  }
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-c2a-${suffix}'
  location: location
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logAnalytics.id
  }
}

// ── Messaging (same queue settings as the hybrid design) ─────────────────────────────────────────
resource serviceBus 'Microsoft.ServiceBus/namespaces@2022-10-01-preview' = {
  name: 'sb-c2a-${suffix}'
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
    requiresDuplicateDetection: true
    duplicateDetectionHistoryTimeWindow: 'PT10M'
  }
}]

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

// ── Database (shared by both architectures; every repetition gets a fresh database on it) ────────
resource mysql 'Microsoft.DBforMySQL/flexibleServers@2024-12-30' = {
  name: 'mysql-c2a-${suffix}'
  location: location
  sku: {
    name: mysqlSkuName
    tier: 'GeneralPurpose'
  }
  properties: {
    version: mysqlVersion
    administratorLogin: dbAdminLogin
    administratorLoginPassword: dbAdminPassword
    storage: {
      storageSizeGB: mysqlStorageGb
      autoGrow: 'Disabled'
      autoIoScaling: 'Disabled'
    }
    backup: {
      backupRetentionDays: 1
      geoRedundantBackup: 'Disabled'
    }
    highAvailability: {
      mode: 'Disabled'
    }
    network: {
      publicNetworkAccess: 'Enabled'
    }
  }
}

// 0.0.0.0 = connections from Azure services only (App Service, Functions, Container Instances).
resource mysqlAzureAccess 'Microsoft.DBforMySQL/flexibleServers/firewallRules@2024-12-30' = {
  parent: mysql
  name: 'AllowAllAzureServicesAndResourcesWithinAzureIps'
  properties: {
    startIpAddress: '0.0.0.0'
    endIpAddress: '0.0.0.0'
  }
}

// ── Compute ──────────────────────────────────────────────────────────────────────────────────────
resource apiPlan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: 'asp-c2a-api-${suffix}'
  location: location
  kind: 'linux'
  sku: {
    name: apiPlanSku
    capacity: 1
  }
  properties: {
    reserved: true
  }
}

resource functionPlan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: 'asp-c2a-func-${suffix}'
  location: location
  kind: 'functionapp'
  sku: {
    name: 'Y1'
    tier: 'Dynamic'
  }
  properties: {}
}

resource functionApp 'Microsoft.Web/sites@2023-12-01' = {
  name: functionAppName
  location: location
  kind: 'functionapp'
  properties: {
    serverFarmId: functionPlan.id
    httpsOnly: true
    siteConfig: {
      netFrameworkVersion: 'v8.0'
      use32BitWorkerProcess: false
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      appSettings: [
        { name: 'FUNCTIONS_WORKER_RUNTIME', value: 'dotnet-isolated' }
        { name: 'FUNCTIONS_EXTENSION_VERSION', value: '~4' }
        { name: 'AzureWebJobsStorage', value: storageConnectionString }
        { name: 'WEBSITE_CONTENTAZUREFILECONNECTIONSTRING', value: storageConnectionString }
        { name: 'WEBSITE_CONTENTSHARE', value: toLower(functionAppName) }
        { name: 'WEBSITE_RUN_FROM_PACKAGE', value: '1' }
        { name: 'APPLICATIONINSIGHTS_CONNECTION_STRING', value: appInsights.properties.ConnectionString }
        { name: 'ServiceBusConnection', value: appAccessRule.listKeys().primaryConnectionString }
        { name: 'Email__ConnectionString', value: emailConnectionString }
        { name: 'Email__FromAddress', value: 'bench@example.com' }
        { name: 'Reliability__RetryBackoff__Enabled', value: string(retryBackoff) }
        // Same log level as locally (Warning) for user code and the host, except the categories that
        // produce execution records (requests) and host start-up traces, needed for cold starts and
        // instance counts. Sampling (5 items/s per instance; ItemCount keeps totals right) keeps a
        // hybrid trial (~20,000 executions) at a few MB, well under the daily cap. Execution counts
        // and GB-s come from the unsampled platform metrics.
        { name: 'Logging__LogLevel__Default', value: 'Warning' }
        { name: 'AzureFunctionsJobHost__logging__logLevel__default', value: 'Warning' }
        { name: 'AzureFunctionsJobHost__logging__logLevel__Host.Results', value: 'Information' }
        { name: 'AzureFunctionsJobHost__logging__logLevel__Host.Aggregator', value: 'Information' }
        { name: 'AzureFunctionsJobHost__logging__logLevel__Host.Startup', value: 'Information' }
        { name: 'AzureFunctionsJobHost__logging__applicationInsights__samplingSettings__isEnabled', value: 'true' }
        { name: 'AzureFunctionsJobHost__logging__applicationInsights__samplingSettings__maxTelemetryItemsPerSecond', value: '5' }
        { name: 'AzureFunctionsJobHost__logging__applicationInsights__samplingSettings__excludedTypes', value: 'Exception' }
        // Timers would not fire during the test window anyway; disabled as in the local benchmark.
        { name: 'AzureWebJobs.SendReminders.Disabled', value: 'true' }
        { name: 'AzureWebJobs.CleanupExpiredRequests.Disabled', value: 'true' }
      ]
    }
  }
  dependsOn: [
    queues
    resultsShare
  ]
}

output storageAccount string = storage.name
output serviceBusNamespace string = serviceBus.name
output mysqlServer string = mysql.name
output mysqlFqdn string = mysql.properties.fullyQualifiedDomainName
output apiPlan string = apiPlan.name
output functionApp string = functionApp.name
output appInsights string = appInsights.name
output logAnalyticsWorkspace string = logAnalytics.name
output logAnalyticsCustomerId string = logAnalytics.properties.customerId
output mockFqdn string = mockFqdn
