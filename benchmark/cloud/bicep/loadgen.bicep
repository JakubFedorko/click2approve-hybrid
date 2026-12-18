// One run of the k6 load generator (images/loadgen) in Container Instances, in the same region as the
// system under test. It runs scripts/rep.sh once and stops (restartPolicy Never, so it is billed only
// while it runs). Results are written to the `results` file share; the database password is passed
// as a secure environment variable (used only to confirm the synthetic users, as run.ps1 does).
param location string = resourceGroup().location
param image string
param name string = 'aci-c2a-loadgen'

@description('Non-secret environment for rep.sh, e.g. { RUN_ID: ..., LEG: ..., BASE_URL: ... }.')
param envVars object

param dbName string
param dbAdminLogin string = 'c2aadmin'

@secure()
param dbAdminPassword string

var suffix = uniqueString(resourceGroup().id)

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: 'crc2a${suffix}'
}

resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' existing = {
  name: 'stc2a${suffix}'
}

resource mysql 'Microsoft.DBforMySQL/flexibleServers@2024-12-30' existing = {
  name: 'mysql-c2a-${suffix}'
}

var plainEnv = [for item in items(envVars): {
  name: item.key
  value: string(item.value)
}]

resource loadgen 'Microsoft.ContainerInstance/containerGroups@2023-05-01' = {
  name: name
  location: location
  properties: {
    osType: 'Linux'
    restartPolicy: 'Never'
    imageRegistryCredentials: [
      {
        server: registry.properties.loginServer
        username: registry.listCredentials().username
        password: registry.listCredentials().passwords[0].value
      }
    ]
    containers: [
      {
        name: 'loadgen'
        properties: {
          image: image
          command: [
            '/bin/bash'
            '/scripts/rep.sh'
          ]
          environmentVariables: concat(plainEnv, [
            { name: 'DB_HOST', value: mysql.properties.fullyQualifiedDomainName }
            { name: 'DB_USER', value: dbAdminLogin }
            { name: 'DB_NAME', value: dbName }
            { name: 'MYSQL_PWD', secureValue: dbAdminPassword }
          ])
          resources: {
            requests: {
              cpu: 2
              memoryInGB: json('4.0')
            }
          }
          volumeMounts: [
            {
              name: 'results'
              mountPath: '/results'
            }
          ]
        }
      }
    ]
    volumes: [
      {
        name: 'results'
        azureFile: {
          shareName: 'results'
          storageAccountName: storage.name
          storageAccountKey: storage.listKeys().keys[0].value
        }
      }
    ]
  }
}

output name string = loadgen.name
