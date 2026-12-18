// The API under test on the shared App Service plan. Deployed once per repetition: the image decides
// the architecture (original or hybrid), dbName gives every repetition a fresh database (EnsureCreated
// builds the schema at start-up, as on a fresh local stack), and arch switches the outbox for hybridrp.
// Settings mirror benchmark/compose/*.yaml; secrets are composed here and never leave Azure.
param location string = resourceGroup().location

@description('Full image reference, e.g. crc2a....azurecr.io/c2a/api-original:20261213.')
param image string

@allowed([
  'original'
  'hybrid'
  'hybridrp'
])
param arch string

param dbName string
param dbAdminLogin string = 'c2aadmin'

@secure()
param dbAdminPassword string

var suffix = uniqueString(resourceGroup().id)
var mockFqdn = 'c2a-mock-${suffix}.${location}.azurecontainer.io'
var isHybrid = arch != 'original'

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: 'crc2a${suffix}'
}

resource apiPlan 'Microsoft.Web/serverfarms@2023-12-01' existing = {
  name: 'asp-c2a-api-${suffix}'
}

resource mysql 'Microsoft.DBforMySQL/flexibleServers@2024-12-30' existing = {
  name: 'mysql-c2a-${suffix}'
}

resource serviceBus 'Microsoft.ServiceBus/namespaces@2022-10-01-preview' existing = {
  name: 'sb-c2a-${suffix}'
}

resource appAccessRule 'Microsoft.ServiceBus/namespaces/AuthorizationRules@2022-10-01-preview' existing = {
  parent: serviceBus
  name: 'click2approve-app'
}

var commonSettings = [
  { name: 'WEBSITES_PORT', value: '5555' }
  { name: 'WEBSITES_ENABLE_APP_SERVICE_STORAGE', value: 'false' }
  { name: 'DOCKER_REGISTRY_SERVER_URL', value: 'https://${registry.properties.loginServer}' }
  { name: 'DOCKER_REGISTRY_SERVER_USERNAME', value: registry.listCredentials().username }
  { name: 'DOCKER_REGISTRY_SERVER_PASSWORD', value: registry.listCredentials().passwords[0].value }
  // As in compose: the Docker environment, Warning logs, no daily limit, e-mail through the ACS SDK.
  { name: 'ASPNETCORE_ENVIRONMENT', value: 'Docker' }
  { name: 'Logging__LogLevel__Default', value: 'Warning' }
  { name: 'Limitations__MaxApprovalRequestsPerDay', value: '100000000' }
  { name: 'Email__IsEnabled', value: 'true' }
  { name: 'Email__FromEmailAddress', value: 'bench@example.com' }
  { name: 'AzureEmailCommunication__ConnectionString', value: 'endpoint=http://${mockFqdn}:8080/;accesskey=YmVuY2htYXJr' }
  { name: 'AzureEmailCommunication__MaxRetryAttempts', value: '3' }
  { name: 'AzureEmailCommunication__RetryDelaySeconds', value: '5' }
  { name: 'ConnectionStrings__Default', value: 'server=${mysql.properties.fullyQualifiedDomainName};database=${dbName};uid=${dbAdminLogin};pwd=${dbAdminPassword};SslMode=Required' }
]

var hybridSettings = isHybrid ? [
  { name: 'ServiceBusConnection', value: appAccessRule.listKeys().primaryConnectionString }
  { name: 'Reliability__Outbox__Enabled', value: arch == 'hybridrp' ? 'true' : 'false' }
] : []

resource site 'Microsoft.Web/sites@2023-12-01' = {
  name: 'app-c2a-api-${suffix}'
  location: location
  kind: 'app,linux,container'
  properties: {
    serverFarmId: apiPlan.id
    httpsOnly: true
    clientAffinityEnabled: false
    siteConfig: {
      linuxFxVersion: 'DOCKER|${image}'
      alwaysOn: true
      ftpsState: 'Disabled'
      minTlsVersion: '1.2'
      appSettings: concat(commonSettings, hybridSettings)
    }
  }
}

output name string = site.name
output hostName string = site.properties.defaultHostName
