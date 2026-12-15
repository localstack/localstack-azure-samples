@description('The name of the bastion host.')
param name string

@description('The name of the bastion host\'s public IP address.')
param publicIpAddressName string

@description('The Azure region of the bastion host.')
param location string

@description('The resource id of the AzureBastionSubnet subnet.')
param subnetId string

@description('The tags of the bastion host and its public IP address.')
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

// The Standard SKU with tunneling enabled lets the Azure CLI open an SSH session to a VM (az network bastion ssh)
resource bastionHost 'Microsoft.Network/bastionHosts@2024-05-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  properties: {
    enableTunneling: true
    ipConfigurations: [
      {
        name: 'bastion-ip-configuration'
        properties: {
          subnet: {
            id: subnetId
          }
          publicIPAddress: {
            id: publicIpAddress.id
          }
        }
      }
    ]
  }
}

@description('The name of the bastion host.')
output name string = bastionHost.name
