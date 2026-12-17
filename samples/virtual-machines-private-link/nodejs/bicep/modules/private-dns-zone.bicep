@description('The name of the private DNS zone.')
param name string

@description('The resource id of the virtual network the zone is linked to.')
param virtualNetworkId string

@description('The name of the A record that names the application.')
param recordName string

@description('The resource id of the private endpoint\'s network interface, whose private IP address the record holds.')
param privateEndpointNetworkInterfaceId string

@description('The tags of the private DNS zone.')
param tags object

// Azure creates no DNS record for a private endpoint to an Application Gateway or a private link service, so the record
// is written here from the address of the endpoint's network interface
resource privateEndpointNetworkInterface 'Microsoft.Network/networkInterfaces@2024-05-01' existing = {
  name: last(split(privateEndpointNetworkInterfaceId, '/'))
}

resource privateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: name
  location: 'global'
  tags: tags
}

resource virtualNetworkLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: privateDnsZone
  name: 'link-to-${last(split(virtualNetworkId, '/'))}'
  location: 'global'
  tags: tags
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: virtualNetworkId
    }
  }
}

resource aRecord 'Microsoft.Network/privateDnsZones/A@2024-06-01' = {
  parent: privateDnsZone
  name: recordName
  properties: {
    ttl: 3600
    aRecords: [
      {
        ipv4Address: privateEndpointNetworkInterface.properties.ipConfigurations[0].properties.privateIPAddress
      }
    ]
  }
}

@description('The fully qualified name of the application.')
output applicationHost string = '${recordName}.${name}'
