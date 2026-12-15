@description('The name of the Application Gateway.')
param name string

@description('The name of the Application Gateway\'s public IP address.')
param publicIpAddressName string

@description('The name of the WAF policy of the Application Gateway.')
param wafPolicyName string

@description('The Azure region of the Application Gateway.')
param location string

@description('The resource id of the Application Gateway\'s own subnet.')
param gatewaySubnetId string

@description('The resource id of the subnet of the private link configuration\'s NAT addresses.')
param privateLinkSubnetId string

@description('The private IP addresses of the web VMs, the members of the backend pool.')
param backendIpAddresses string[]

@description('The port the listener and the web VMs serve HTTP on.')
param httpPort int

@description('The tags of the Application Gateway, its public IP address and its WAF policy.')
param tags object

// The names the Azure CLI gives these parts in scripts/deploy.sh, so the private endpoint names the same group id. The
// one exception is the gateway IP configuration: the Azure CLI names it appGatewayFrontendIP too, and this template
// gives it a name of its own, which no other resource refers to.
var frontendIpConfigurationName = 'appGatewayFrontendIP'
var frontendPortName = 'appGatewayFrontendPort'
var gatewayIpConfigurationName = 'appGatewayFrontendIPConfiguration'
var backendPoolName = 'appGatewayBackendPool'
var backendHttpSettingsName = 'appGatewayBackendHttpSettings'
var httpListenerName = 'appGatewayHttpListener'
var routingRuleName = 'rule1'
var probeName = 'http-probe'
var privateLinkConfigurationName = 'private-link'

// The parts of the gateway refer to each other by id, before the gateway exists
var gatewayId = resourceId('Microsoft.Network/applicationGateways', name)

resource wafPolicy 'Microsoft.Network/ApplicationGatewayWebApplicationFirewallPolicies@2024-05-01' = {
  name: wafPolicyName
  location: location
  tags: tags
  properties: {
    policySettings: {
      state: 'Enabled'
      mode: 'Prevention'
      requestBodyCheck: true
    }
    managedRules: {
      managedRuleSets: [
        {
          ruleSetType: 'Microsoft_DefaultRuleSet'
          ruleSetVersion: '2.1'
        }
      ]
    }
  }
}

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

// A v2 gateway outside a network-isolated deployment needs a public frontend IP configuration. Its private link
// configuration hangs on that frontend, so the listener on it also serves the private endpoints of the consumer's network.
resource applicationGateway 'Microsoft.Network/applicationGateways@2024-05-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'WAF_v2'
      tier: 'WAF_v2'
      capacity: 1
    }
    firewallPolicy: {
      id: wafPolicy.id
    }
    gatewayIPConfigurations: [
      {
        name: gatewayIpConfigurationName
        properties: {
          subnet: {
            id: gatewaySubnetId
          }
        }
      }
    ]
    frontendIPConfigurations: [
      {
        name: frontendIpConfigurationName
        properties: {
          publicIPAddress: {
            id: publicIpAddress.id
          }
          privateLinkConfiguration: {
            id: '${gatewayId}/privateLinkConfigurations/${privateLinkConfigurationName}'
          }
        }
      }
    ]
    frontendPorts: [
      {
        name: frontendPortName
        properties: {
          port: httpPort
        }
      }
    ]
    backendAddressPools: [
      {
        name: backendPoolName
        properties: {
          backendAddresses: [
            for ipAddress in backendIpAddresses: {
              ipAddress: ipAddress
            }
          ]
        }
      }
    ]
    probes: [
      {
        name: probeName
        properties: {
          protocol: 'Http'
          host: '127.0.0.1'
          path: '/'
          interval: 15
          timeout: 15
          unhealthyThreshold: 3
          pickHostNameFromBackendHttpSettings: false
        }
      }
    ]
    backendHttpSettingsCollection: [
      {
        name: backendHttpSettingsName
        properties: {
          port: httpPort
          protocol: 'Http'
          cookieBasedAffinity: 'Disabled'
          requestTimeout: 30
          probe: {
            id: '${gatewayId}/probes/${probeName}'
          }
        }
      }
    ]
    httpListeners: [
      {
        name: httpListenerName
        properties: {
          frontendIPConfiguration: {
            id: '${gatewayId}/frontendIPConfigurations/${frontendIpConfigurationName}'
          }
          frontendPort: {
            id: '${gatewayId}/frontendPorts/${frontendPortName}'
          }
          protocol: 'Http'
        }
      }
    ]
    requestRoutingRules: [
      {
        name: routingRuleName
        properties: {
          ruleType: 'Basic'
          priority: 100
          httpListener: {
            id: '${gatewayId}/httpListeners/${httpListenerName}'
          }
          backendAddressPool: {
            id: '${gatewayId}/backendAddressPools/${backendPoolName}'
          }
          backendHttpSettings: {
            id: '${gatewayId}/backendHttpSettingsCollection/${backendHttpSettingsName}'
          }
        }
      }
    ]
    privateLinkConfigurations: [
      {
        name: privateLinkConfigurationName
        properties: {
          ipConfigurations: [
            {
              name: 'private-link-ip-configuration'
              properties: {
                privateIPAllocationMethod: 'Dynamic'
                primary: true
                subnet: {
                  id: privateLinkSubnetId
                }
              }
            }
          ]
        }
      }
    ]
  }
}

@description('The resource id of the Application Gateway, which a private endpoint targets.')
output id string = applicationGateway.id

@description('The name of the frontend IP configuration with the private link configuration: a private endpoint\'s group id.')
output frontendIpConfigurationName string = frontendIpConfigurationName
