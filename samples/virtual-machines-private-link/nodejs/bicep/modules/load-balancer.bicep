@description('The name of the internal load balancer.')
param name string

@description('The name of the private link service on the load balancer\'s frontend.')
param privateLinkServiceName string

@description('The Azure region of the load balancer.')
param location string

@description('The resource id of the subnet of the load balancer\'s frontend.')
param frontendSubnetId string

@description('The resource id of the subnet of the private link service\'s NAT address.')
param privateLinkSubnetId string

@description('The name of the backend pool, which the web VMs\' network interfaces join.')
param backendPoolName string

@description('The port the load balancer and the web VMs serve HTTP on.')
param httpPort int

@description('The tags of the load balancer and the private link service.')
param tags object

var frontendIpConfigurationName = 'frontend'
var probeName = 'http-probe'

// The parts of the load balancer refer to each other by id, before it exists
var loadBalancerId = resourceId('Microsoft.Network/loadBalancers', name)

// The frontend takes a private address of the backend subnet; an HTTP probe checks nginx on each VM, and a rule spreads
// TCP port 80 over the pool
resource loadBalancer 'Microsoft.Network/loadBalancers@2024-05-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: 'Standard'
    tier: 'Regional'
  }
  properties: {
    frontendIPConfigurations: [
      {
        name: frontendIpConfigurationName
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          subnet: {
            id: frontendSubnetId
          }
        }
      }
    ]
    backendAddressPools: [
      {
        name: backendPoolName
      }
    ]
    probes: [
      {
        name: probeName
        properties: {
          protocol: 'Http'
          port: httpPort
          requestPath: '/'
          intervalInSeconds: 5
          numberOfProbes: 1
          probeThreshold: 1
        }
      }
    ]
    loadBalancingRules: [
      {
        name: 'http'
        properties: {
          frontendIPConfiguration: {
            id: '${loadBalancerId}/frontendIPConfigurations/${frontendIpConfigurationName}'
          }
          backendAddressPool: {
            id: '${loadBalancerId}/backendAddressPools/${backendPoolName}'
          }
          probe: {
            id: '${loadBalancerId}/probes/${probeName}'
          }
          protocol: 'Tcp'
          frontendPort: httpPort
          backendPort: httpPort
          enableFloatingIP: false
          idleTimeoutInMinutes: 4
          loadDistribution: 'Default'
        }
      }
    ]
  }
}

// The private link service on the load balancer's frontend, with its NAT address in the private link subnet
resource privateLinkService 'Microsoft.Network/privateLinkServices@2024-05-01' = {
  name: privateLinkServiceName
  location: location
  tags: tags
  properties: {
    loadBalancerFrontendIpConfigurations: [
      {
        id: loadBalancer.properties.frontendIPConfigurations[0].id
      }
    ]
    ipConfigurations: [
      {
        name: 'nat-ip-configuration'
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          privateIPAddressVersion: 'IPv4'
          primary: true
          subnet: {
            id: privateLinkSubnetId
          }
        }
      }
    ]
  }
}

@description('The resource id of the backend pool, which the network interfaces of the web VMs join.')
output backendPoolId string = loadBalancer.properties.backendAddressPools[0].id

@description('The resource id of the private link service, which a private endpoint targets.')
output privateLinkServiceId string = privateLinkService.id
