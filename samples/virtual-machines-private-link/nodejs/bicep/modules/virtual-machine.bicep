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

@description('The protected settings of a Custom Script Extension (version 2) to run on the virtual machine, such as its commandToExecute. No extension when empty. Not a secure parameter: the sample\'s command holds no secret.')
param customScriptProtectedSettings object = {}

@description('The resource id of the user-assigned managed identity the Azure Monitor Agent signs in with. The VM gets it, and the agent\'s settings name it.')
param monitorAgentIdentityId string

@description('The resource id of the data collection rule associated with the VM, which tells the Azure Monitor Agent what to collect and where to send it.')
param dataCollectionRuleId string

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
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${monitorAgentIdentityId}': {}
    }
  }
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

// The Custom Script Extension for Linux, version 2, which runs a command in the VM's guest as root and reports its output
// in the extension's instance view
resource customScriptExtension 'Microsoft.Compute/virtualMachines/extensions@2024-07-01' = if (!empty(customScriptProtectedSettings)) {
  parent: virtualMachine
  name: 'custom-script'
  location: location
  tags: tags
  properties: {
    publisher: 'Microsoft.Azure.Extensions'
    type: 'CustomScript'
    typeHandlerVersion: '2.1'
    autoUpgradeMinorVersion: true
    protectedSettings: customScriptProtectedSettings
  }
}

// The Azure Monitor Agent, which signs in with the user-assigned managed identity its settings name (by resource id) and
// sends what the data collection rules associated with the VM ask for. With automatic minor version upgrades, Azure
// installs the newest 1.x version the region offers, and automatic upgrades keep it current. It waits for the Custom
// Script Extension, so the VM handles one extension operation at a time.
resource monitorAgentExtension 'Microsoft.Compute/virtualMachines/extensions@2024-07-01' = {
  parent: virtualMachine
  name: 'AzureMonitorLinuxAgent'
  location: location
  tags: tags
  properties: {
    publisher: 'Microsoft.Azure.Monitor'
    type: 'AzureMonitorLinuxAgent'
    typeHandlerVersion: '1.0'
    autoUpgradeMinorVersion: true
    enableAutomaticUpgrade: true
    settings: {
      authentication: {
        managedIdentity: {
          'identifier-name': 'mi_res_id'
          'identifier-value': monitorAgentIdentityId
        }
      }
    }
  }
  dependsOn: [
    customScriptExtension
  ]
}

// The association of the data collection rule with the VM, an extension resource of the VM
resource dataCollectionRuleAssociation 'Microsoft.Insights/dataCollectionRuleAssociations@2023-03-11' = {
  name: '${last(split(dataCollectionRuleId, '/'))}-association'
  scope: virtualMachine
  properties: {
    description: 'Sends the VM\'s Syslog events and performance counters to the Log Analytics workspace'
    dataCollectionRuleId: dataCollectionRuleId
  }
}

@description('The resource id of the virtual machine.')
output id string = virtualMachine.id

@description('The private IP address of the virtual machine.')
output privateIpAddress string = networkInterface.properties.ipConfigurations[0].properties.privateIPAddress
