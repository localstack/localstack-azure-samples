@description('The name of the network security group.')
param name string

@description('The Azure region of the network security group.')
param location string

@description('The port the web VMs serve HTTP on.')
param httpPort int

@description('The tags of the network security group.')
param tags object

// Lets HTTP in from the virtual network: the Application Gateway subnet and the private link NAT addresses. The load
// balancer's health probes come from 168.63.129.16 and are let in by the default AllowAzureLoadBalancerInBound rule.
resource networkSecurityGroup 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'AllowHttpFromVirtualNetwork'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: string(httpPort)
        }
      }
    ]
  }
}

@description('The resource id of the network security group.')
output id string = networkSecurityGroup.id
