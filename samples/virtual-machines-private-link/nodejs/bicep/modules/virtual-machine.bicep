@description('The name of the virtual machine, also its host name.')
param name string

@description('The Azure region of the virtual machine.')
param location string

@description('The resource id of the subnet of the virtual machine\'s network interface.')
param subnetId string

@description('The size of the virtual machine.')
param vmSize string

@description('The name of the admin user.')
param adminUsername string

@description('The SSH public key of the admin user.')
param sshPublicKey string

@description('The custom data of the virtual machine, base64-encoded: a cloud-init file. None when omitted.')
param customData string?

@description('The resource ids of the load balancer backend pools the network interface joins.')
param loadBalancerBackendPoolIds string[] = []

@description('The tags of the virtual machine and its network interface.')
param tags object

resource networkInterface 'Microsoft.Network/networkInterfaces@2024-05-01' = {
  name: '${name}-nic'
  location: location
  tags: tags
  properties: {
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          subnet: {
            id: subnetId
          }
          loadBalancerBackendAddressPools: [
            for poolId in loadBalancerBackendPoolIds: {
              id: poolId
            }
          ]
        }
      }
    ]
  }
}

resource virtualMachine 'Microsoft.Compute/virtualMachines@2024-07-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    hardwareProfile: {
      vmSize: vmSize
    }
    storageProfile: {
      imageReference: {
        publisher: 'Canonical'
        offer: 'ubuntu-24_04-lts'
        sku: 'server'
        version: 'latest'
      }
      osDisk: {
        createOption: 'FromImage'
        deleteOption: 'Delete'
        managedDisk: {
          storageAccountType: 'Standard_LRS'
        }
      }
    }
    osProfile: {
      computerName: name
      adminUsername: adminUsername
      customData: customData
      linuxConfiguration: {
        disablePasswordAuthentication: true
        ssh: {
          publicKeys: [
            {
              path: '/home/${adminUsername}/.ssh/authorized_keys'
              keyData: sshPublicKey
            }
          ]
        }
      }
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: networkInterface.id
          properties: {
            deleteOption: 'Delete'
          }
        }
      ]
    }
  }
}

@description('The resource id of the virtual machine.')
output id string = virtualMachine.id

@description('The private IP address of the virtual machine.')
output privateIpAddress string = networkInterface.properties.ipConfigurations[0].properties.privateIPAddress
