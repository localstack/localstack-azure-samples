@description('The name of the NAT gateway.')
param name string

@description('The name of the NAT gateway\'s public IP address.')
param publicIpAddressName string

@description('The Azure region of the NAT gateway.')
param location string

@description('The tags of the NAT gateway and its public IP address.')
param tags object

resource publicIpAddress 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: publicIpAddressName
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

resource natGateway 'Microsoft.Network/natGateways@2024-05-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    idleTimeoutInMinutes: 4
    publicIpAddresses: [
      {
        id: publicIpAddress.id
      }
    ]
  }
}

@description('The resource id of the NAT gateway.')
output id string = natGateway.id
