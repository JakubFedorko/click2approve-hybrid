// Container registry for the four test images: both APIs (the exact images the local benchmark
// built), the e-mail mock and the k6 load generator. Deployed before the rest so pushing can start
// while the database is still being created. The admin user lets App Service and Container
// Instances pull with credentials that never leave Azure (listCredentials inside the templates).
param location string = resourceGroup().location

var suffix = uniqueString(resourceGroup().id)

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: 'crc2a${suffix}'
  location: location
  sku: {
    name: 'Basic'
  }
  properties: {
    adminUserEnabled: true
  }
}

output name string = registry.name
output loginServer string = registry.properties.loginServer
