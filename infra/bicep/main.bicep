param location string = resourceGroup().location
param environmentName string = 'dev'
param prefix string = 'c2a'

var sbName = 'sb-${prefix}-${environmentName}-${uniqueString(resourceGroup().id)}'
var storageName = toLower('st${prefix}${environmentName}${uniqueString(resourceGroup().id)}')
var funcName = 'func-${prefix}-${environmentName}-${uniqueString(resourceGroup().id)}'
var kvName = 'kv-${prefix}-${environmentName}-${uniqueString(resourceGroup().id)}'

resource serviceBus 'Microsoft.ServiceBus/namespaces@2022-10-01-preview' = {
  name: sbName
  location: location
  sku: {
    name: 'Standard'
    tier: 'Standard'
  }
}

resource approvalNotificationsQueue 'Microsoft.ServiceBus/namespaces/queues@2022-10-01-preview' = {
  name: '${serviceBus.name}/approval-notifications'
  properties: {
    maxDeliveryCount: 5
    lockDuration: 'PT30S'
    deadLetteringOnMessageExpiration: true
  }
}

resource workflowEventsQueue 'Microsoft.ServiceBus/namespaces/queues@2022-10-01-preview' = {
  name: '${serviceBus.name}/workflow-events'
  properties: {
    maxDeliveryCount: 5
    lockDuration: 'PT30S'
    deadLetteringOnMessageExpiration: true
  }
}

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
  }
}

resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2023-01-01' = {
  name: '${storage.name}/default'
  properties: {
    deleteRetentionPolicy: {
      enabled: true
      days: 7
    }
  }
}

resource userFilesContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-01-01' = {
  name: '${storage.name}/default/user-files'
  properties: {
    publicAccess: 'None'
  }
  dependsOn: [
    blobService
  ]
}

resource functionPlan 'Microsoft.Web/serverfarms@2023-12-01' = {
  name: 'asp-${prefix}-${environmentName}-${uniqueString(resourceGroup().id)}'
  location: location
  sku: {
    name: 'Y1'
    tier: 'Dynamic'
  }
  kind: 'functionapp'
}

var storageConnectionString = 'DefaultEndpointsProtocol=https;AccountName=${storage.name};AccountKey=${listKeys(storage.id, storage.apiVersion).keys[0].value};EndpointSuffix=${environment().suffixes.storage}'

resource functionApp 'Microsoft.Web/sites@2023-12-01' = {
  name: funcName
  location: location
  kind: 'functionapp'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    httpsOnly: true
    siteConfig: {
      ftpsState: 'Disabled'
      appSettings: [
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
      ]
    }
    serverFarmId: functionPlan.id
  }
}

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
output storageAccount string = storage.name
output functionAppName string = functionApp.name
output keyVaultName string = keyVault.name
