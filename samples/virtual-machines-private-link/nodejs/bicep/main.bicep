@description('The prefix of every resource name.')
param prefix string

@description('The suffix of every resource name.')
param suffix string

@description('The Azure region of the resources.')
param location string = resourceGroup().location

@description('What sits in front of the two web VMs: an Application Gateway (WAF_v2) with a private link configuration, or a Standard internal load balancer with a private link service.')
@allowed([
  'ApplicationGateway'
  'LoadBalancer'
])
param frontendType string = 'ApplicationGateway'

@description('The size of the three VMs.')
param vmSize string = 'Standard_B1s'

@description('The name of the VMs\' admin user.')
param adminUsername string = 'azureuser'

@description('The SSH public key of the VMs\' admin user.')
param sshPublicKey string

@description('The tags of every resource.')
param tags object = {
  environment: 'test'
  iac: 'bicep'
}

var isApplicationGateway = frontendType == 'ApplicationGateway'
var httpPort = 80
var backendSubnetName = 'BackendSubnet'
var privateLinkSubnetName = 'PrivateLinkSubnet'
var appGatewaySubnetName = 'AppGatewaySubnet'
var clientSubnetName = 'DefaultSubnet'
var bastionSubnetName = 'AzureBastionSubnet'
var serverVirtualNetworkName = '${prefix}-server-vnet-${suffix}'
var clientVirtualNetworkName = '${prefix}-client-vnet-${suffix}'
var loadBalancerName = '${prefix}-ilb-${suffix}'
var loadBalancerBackendPoolName = 'web-pool'
var webVmNames = [
  '${prefix}-web-vm-1-${suffix}'
  '${prefix}-web-vm-2-${suffix}'
]
var privateDnsZoneName = '${prefix}.internal'
var privateDnsRecordName = 'app'

module backendNetworkSecurityGroup 'modules/network-security-group.bicep' = {
  params: {
    name: '${prefix}-backend-nsg-${suffix}'
    location: location
    httpPort: httpPort
    tags: tags
  }
}

module natGateway 'modules/nat-gateway.bicep' = {
  params: {
    name: '${prefix}-nat-gateway-${suffix}'
    publicIpAddressName: '${prefix}-nat-gateway-pip-${suffix}'
    location: location
    tags: tags
  }
}

// The NAT gateway of the consumer's default subnet: the client VM has no other way out, and its Azure Monitor Agent needs
// one to reach Azure Monitor. A NAT gateway serves the subnets of a single virtual network, so each network has its own.
module clientNatGateway 'modules/nat-gateway.bicep' = {
  params: {
    name: '${prefix}-client-nat-gateway-${suffix}'
    publicIpAddressName: '${prefix}-client-nat-gateway-pip-${suffix}'
    location: location
    tags: tags
  }
}

// Monitoring: the Log Analytics workspace, the user-assigned managed identity the Azure Monitor Agent signs in with, and
// the data collection rule for Linux, whose data sources src/monitoring/data-sources.json holds for the three methods
module logAnalyticsWorkspace 'modules/log-analytics-workspace.bicep' = {
  params: {
    name: '${prefix}-log-analytics-${suffix}'
    location: location
    tags: tags
  }
}

module monitorAgentIdentity 'modules/managed-identity.bicep' = {
  params: {
    name: '${prefix}-monitor-agent-identity-${suffix}'
    location: location
    tags: tags
  }
}

module dataCollectionRule 'modules/data-collection-rule.bicep' = {
  params: {
    name: '${prefix}-vm-dcr-${suffix}'
    location: location
    dataSources: loadJsonContent('../src/monitoring/data-sources.json')
    workspaceId: logAnalyticsWorkspace.outputs.id
    tags: tags
  }
}

// The provider's network: the web VMs (and the load balancer's frontend) in the backend subnet, which sends its outbound
// traffic through the NAT gateway; the Application Gateway's own subnet; the subnet of the private link NAT addresses
module serverVirtualNetwork 'modules/virtual-network.bicep' = {
  params: {
    name: serverVirtualNetworkName
    location: location
    addressPrefix: '10.21.0.0/16'
    subnets: concat(
      [
        {
          name: backendSubnetName
          addressPrefix: '10.21.1.0/24'
          networkSecurityGroupId: backendNetworkSecurityGroup.outputs.id
          natGatewayId: natGateway.outputs.id
        }
        {
          name: privateLinkSubnetName
          addressPrefix: '10.21.2.0/24'
          privateLinkServiceNetworkPolicies: 'Disabled'
        }
      ],
      isApplicationGateway
        ? [
            {
              name: appGatewaySubnetName
              addressPrefix: '10.21.0.0/24'
            }
          ]
        : []
    )
    tags: tags
  }
}

// The consumer's network, not peered with the provider's
module clientVirtualNetwork 'modules/virtual-network.bicep' = {
  params: {
    name: clientVirtualNetworkName
    location: location
    addressPrefix: '10.22.0.0/16'
    subnets: [
      {
        name: clientSubnetName
        addressPrefix: '10.22.0.0/24'
        natGatewayId: clientNatGateway.outputs.id
      }
      {
        name: bastionSubnetName
        addressPrefix: '10.22.1.0/26'
      }
    ]
    tags: tags
  }
}

var backendSubnetId = serverVirtualNetwork.outputs.subnetIds[backendSubnetName]
var privateLinkSubnetId = serverVirtualNetwork.outputs.subnetIds[privateLinkSubnetName]
var clientSubnetId = clientVirtualNetwork.outputs.subnetIds[clientSubnetName]

// In the load balancer variant the web VMs' network interfaces join its backend pool, so the load balancer comes first
module loadBalancer 'modules/load-balancer.bicep' = if (!isApplicationGateway) {
  params: {
    name: loadBalancerName
    privateLinkServiceName: '${prefix}-pls-${suffix}'
    location: location
    frontendSubnetId: backendSubnetId
    privateLinkSubnetId: privateLinkSubnetId
    backendPoolName: loadBalancerBackendPoolName
    httpPort: httpPort
    tags: tags
  }
}

module webVirtualMachines 'modules/virtual-machine.bicep' = [
  for webVmName in webVmNames: {
    params: {
      name: webVmName
      location: location
      subnetId: backendSubnetId
      vmSize: vmSize
      adminUsername: adminUsername
      sshPublicKey: sshPublicKey
      customData: loadFileAsBase64('../src/server/cloud-init.yaml')
      // For demonstration only: cloud-init already configures the web VMs
      customScriptProtectedSettings: loadJsonContent('../src/server/custom-script-settings.json')
      monitorAgentIdentityId: monitorAgentIdentity.outputs.id
      dataCollectionRuleId: dataCollectionRule.outputs.id
      loadBalancerBackendPoolIds: isApplicationGateway
        ? []
        : [
            loadBalancer!.outputs.backendPoolId
          ]
      tags: tags
    }
  }
]

module clientVirtualMachine 'modules/virtual-machine.bicep' = {
  params: {
    name: '${prefix}-client-vm-${suffix}'
    location: location
    subnetId: clientSubnetId
    vmSize: vmSize
    adminUsername: adminUsername
    sshPublicKey: sshPublicKey
    customData: loadFileAsBase64('../src/client/cloud-init.yaml')
    monitorAgentIdentityId: monitorAgentIdentity.outputs.id
    dataCollectionRuleId: dataCollectionRule.outputs.id
    tags: tags
  }
}

// In the Application Gateway variant the backend pool lists the web VMs' private IP addresses
module applicationGateway 'modules/application-gateway.bicep' = if (isApplicationGateway) {
  params: {
    name: '${prefix}-app-gateway-${suffix}'
    publicIpAddressName: '${prefix}-app-gateway-pip-${suffix}'
    wafPolicyName: '${prefix}-waf-policy-${suffix}'
    location: location
    gatewaySubnetId: serverVirtualNetwork.outputs.subnetIds[appGatewaySubnetName]
    privateLinkSubnetId: privateLinkSubnetId
    backendIpAddresses: [for index in range(0, length(webVmNames)): webVirtualMachines[index].outputs.privateIpAddress]
    httpPort: httpPort
    tags: tags
  }
}

// The private endpoint in the consumer's network: to the Application Gateway, naming its frontend IP configuration as
// the group id, or to the private link service
module privateEndpoint 'modules/private-endpoint.bicep' = {
  params: {
    name: '${prefix}-private-endpoint-${suffix}'
    connectionName: '${prefix}-private-endpoint-connection-${suffix}'
    location: location
    subnetId: clientSubnetId
    privateLinkResourceId: isApplicationGateway ? applicationGateway!.outputs.id : loadBalancer!.outputs.privateLinkServiceId
    groupIds: isApplicationGateway ? [applicationGateway!.outputs.frontendIpConfigurationName] : []
    tags: tags
  }
}

module privateDnsZone 'modules/private-dns-zone.bicep' = {
  params: {
    name: privateDnsZoneName
    virtualNetworkId: clientVirtualNetwork.outputs.id
    recordName: privateDnsRecordName
    privateEndpointNetworkInterfaceId: privateEndpoint.outputs.networkInterfaceId
    tags: tags
  }
}

module bastionHost 'modules/bastion-host.bicep' = {
  params: {
    name: '${prefix}-bastion-${suffix}'
    publicIpAddressName: '${prefix}-bastion-pip-${suffix}'
    location: location
    subnetId: clientVirtualNetwork.outputs.subnetIds[bastionSubnetName]
    tags: tags
  }
}

@description('The variant that was deployed.')
output frontendType string = frontendType

@description('The name the application answers to on the client VM.')
output applicationHost string = privateDnsZone.outputs.applicationHost

@description('The name of the bastion host that reaches the client VM.')
output bastionName string = bastionHost.outputs.name

@description('The resource id of the client VM.')
output clientVmId string = clientVirtualMachine.outputs.id

@description('The name of the Log Analytics workspace that receives the VMs\' monitoring data.')
output logAnalyticsWorkspaceName string = logAnalyticsWorkspace.outputs.name

@description('The workspace id (customer id) of the Log Analytics workspace, which az monitor log-analytics query takes.')
output logAnalyticsWorkspaceCustomerId string = logAnalyticsWorkspace.outputs.customerId
