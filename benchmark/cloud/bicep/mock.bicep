// The e-mail mock (benchmark/email-mock/server.py's handler, unchanged, served with TCP_NODELAY: see
// images/email-mock/serve_nodelay.py) in Container Instances with a fixed public DNS name, so the APIs
// and the Functions can reach it with the ACS SDK like a real provider.
// Only port 8080 is exposed; the data it holds is synthetic and the group lives for a few hours.
param location string = resourceGroup().location
param image string

@description('Simulated provider latency per send, as in the local benchmark (EmailDelayMs).')
param delayMs int = 150

var suffix = uniqueString(resourceGroup().id)

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: 'crc2a${suffix}'
}

resource mock 'Microsoft.ContainerInstance/containerGroups@2023-05-01' = {
  name: 'aci-c2a-mock'
  location: location
  properties: {
    osType: 'Linux'
    restartPolicy: 'Always'
    imageRegistryCredentials: [
      {
        server: registry.properties.loginServer
        username: registry.listCredentials().username
        password: registry.listCredentials().passwords[0].value
      }
    ]
    ipAddress: {
      type: 'Public'
      dnsNameLabel: 'c2a-mock-${suffix}'
      ports: [
        {
          port: 8080
          protocol: 'TCP'
        }
      ]
    }
    containers: [
      {
        name: 'email-mock'
        properties: {
          image: image
          ports: [
            {
              port: 8080
              protocol: 'TCP'
            }
          ]
          environmentVariables: [
            {
              name: 'EMAIL_DELAY_MS'
              value: string(delayMs)
            }
          ]
          resources: {
            requests: {
              cpu: 1
              memoryInGB: json('1.0')
            }
          }
        }
      }
    ]
  }
}

output fqdn string = mock.properties.ipAddress.fqdn
