@description('The name of the private endpoint.')
param name string

@description('The name of the private endpoint\'s connection.')
param connectionName string

@description('The Azure region of the private endpoint.')
param location string

@description('The resource id of the subnet of the private endpoint.')
param subnetId string

@description('The resource id of what the private endpoint connects to: the Application Gateway or the private link service.')
param privateLinkResourceId string

@description('The group ids of the connection: the name of the Application Gateway\'s frontend IP configuration, none for a private link service.')
param groupIds string[] = []

@description('The tags of the private endpoint.')
param tags object

resource privateEndpoint 'Microsoft.Network/privateEndpoints@2024-05-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    subnet: {
      id: subnetId
    }
    privateLinkServiceConnections: [
      {
        name: connectionName
        properties: {
          privateLinkServiceId: privateLinkResourceId
          groupIds: groupIds
        }
      }
    ]
  }
}

@description('The resource id of the private endpoint\'s network interface, which holds its private IP address.')
output networkInterfaceId string = privateEndpoint.properties.networkInterfaces[0].id
