@description('The name of the virtual network.')
param name string

@description('The Azure region of the virtual network.')
param location string

@description('The address prefix of the virtual network.')
param addressPrefix string

@description('The subnets of the virtual network.')
param subnets subnetType[]

@description('The tags of the virtual network.')
param tags object

type subnetType = {
  @description('The name of the subnet.')
  name: string

  @description('The address prefix of the subnet.')
  addressPrefix: string

  @description('The resource id of the network security group of the subnet.')
  networkSecurityGroupId: string?

  @description('The resource id of the NAT gateway of the subnet.')
  natGatewayId: string?

  @description('Whether the private link service network policies of the subnet apply. A private link configuration or a private link service needs them disabled on the subnet of its NAT addresses.')
  privateLinkServiceNetworkPolicies: ('Enabled' | 'Disabled')?
}

resource virtualNetwork 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        addressPrefix
      ]
    }
    subnets: [
      for subnet in subnets: {
        name: subnet.name
        properties: {
          addressPrefix: subnet.addressPrefix
          networkSecurityGroup: subnet.?networkSecurityGroupId == null ? null : { id: subnet.networkSecurityGroupId! }
          natGateway: subnet.?natGatewayId == null ? null : { id: subnet.natGatewayId! }
          privateLinkServiceNetworkPolicies: subnet.?privateLinkServiceNetworkPolicies ?? 'Enabled'
        }
      }
    ]
  }
}

@description('The resource id of the virtual network.')
output id string = virtualNetwork.id

@description('The name of the virtual network.')
output name string = virtualNetwork.name

@description('The resource ids of the subnets, by subnet name.')
output subnetIds object = toObject(virtualNetwork.properties.subnets, subnet => subnet.name, subnet => subnet.id)
