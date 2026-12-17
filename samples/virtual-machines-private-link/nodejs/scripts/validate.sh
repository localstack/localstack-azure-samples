#!/bin/bash
set -euo pipefail

# Checks the deployed resources, whichever way they were deployed (Azure CLI, Bicep or Terraform), and exits non-zero
# on any mismatch. FRONTEND_TYPE must name the variant that was deployed. scripts/call-app.sh then proves the traffic
# path from the client VM.
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
FRONTEND_TYPE="${FRONTEND_TYPE:-ApplicationGateway}"
RESOURCE_GROUP_NAME="${PREFIX}-rg"
SERVER_VNET_NAME="${PREFIX}-server-vnet-${SUFFIX}"
BACKEND_SUBNET_NAME='BackendSubnet'
PRIVATE_LINK_SUBNET_NAME='PrivateLinkSubnet'
CLIENT_VNET_NAME="${PREFIX}-client-vnet-${SUFFIX}"
CLIENT_SUBNET_NAME='DefaultSubnet'
NAT_GATEWAY_NAME="${PREFIX}-nat-gateway-${SUFFIX}"
CLIENT_NAT_GATEWAY_NAME="${PREFIX}-client-nat-gateway-${SUFFIX}"
BACKEND_NSG_NAME="${PREFIX}-backend-nsg-${SUFFIX}"
WEB_VM_NAMES=("${PREFIX}-web-vm-1-${SUFFIX}" "${PREFIX}-web-vm-2-${SUFFIX}")
CLIENT_VM_NAME="${PREFIX}-client-vm-${SUFFIX}"
ADMIN_USERNAME='azureuser'
WAF_POLICY_NAME="${PREFIX}-waf-policy-${SUFFIX}"
APP_GATEWAY_NAME="${PREFIX}-app-gateway-${SUFFIX}"
LOAD_BALANCER_NAME="${PREFIX}-ilb-${SUFFIX}"
PRIVATE_LINK_SERVICE_NAME="${PREFIX}-pls-${SUFFIX}"
PRIVATE_ENDPOINT_NAME="${PREFIX}-private-endpoint-${SUFFIX}"
PRIVATE_DNS_ZONE_NAME="${PREFIX}.internal"
PRIVATE_DNS_RECORD_NAME='app'
BASTION_NAME="${PREFIX}-bastion-${SUFFIX}"
CUSTOM_SCRIPT_EXTENSION_NAME='custom-script'
LOG_ANALYTICS_WORKSPACE_NAME="${PREFIX}-log-analytics-${SUFFIX}"
MONITOR_AGENT_IDENTITY_NAME="${PREFIX}-monitor-agent-identity-${SUFFIX}"
DATA_COLLECTION_RULE_NAME="${PREFIX}-vm-dcr-${SUFFIX}"
MONITOR_AGENT_EXTENSION_NAME='AzureMonitorLinuxAgent'

if [[ "$FRONTEND_TYPE" != "ApplicationGateway" && "$FRONTEND_TYPE" != "LoadBalancer" ]]; then
	echo "FRONTEND_TYPE must be ApplicationGateway or LoadBalancer, not [$FRONTEND_TYPE]"
	exit 1
fi

FAILED=0

# Compares a value read from Azure with the expected one, and records a mismatch
expect() {
	local description="$1" actual="$2" expected="$3"
	actual=$(echo "$actual" | tr -d '\r')
	if [[ "$actual" == "$expected" ]]; then
		echo "OK: $description is [$actual]"
	else
		echo "FAILED: $description is [$actual], expected [$expected]"
		FAILED=1
	fi
}

# Resource ids are case-insensitive, and Azure does not always return them in the case they were written in
lower() {
	echo "$1" | tr '[:upper:]' '[:lower:]'
}

# Reads one value with an az command, or an empty string when the resource is missing
read_value() {
	"$@" --output tsv --only-show-errors 2>/dev/null || true
}

if ! az group show --name "$RESOURCE_GROUP_NAME" --only-show-errors --output none &>/dev/null; then
	echo "The [$RESOURCE_GROUP_NAME] resource group does not exist; deploy the sample first. Exiting."
	exit 1
fi

echo "Validating the [$FRONTEND_TYPE] variant in the [$RESOURCE_GROUP_NAME] resource group..."

# 1. The backend subnet sends its outbound traffic through the NAT gateway, which has a Standard static public IP
# address, and is protected by the network security group
NAT_GATEWAY_ID=$(read_value az network nat gateway show --name "$NAT_GATEWAY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query id)
SUBNET_NAT_GATEWAY_ID=$(read_value az network vnet subnet show --name "$BACKEND_SUBNET_NAME" --vnet-name "$SERVER_VNET_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query natGateway.id)
expect "the NAT gateway of the [$BACKEND_SUBNET_NAME] subnet" "$(lower "$SUBNET_NAT_GATEWAY_ID")" "$(lower "$NAT_GATEWAY_ID")"
[[ -n "$NAT_GATEWAY_ID" ]] || { echo "FAILED: the [$NAT_GATEWAY_NAME] NAT gateway does not exist"; FAILED=1; }
NAT_PUBLIC_IP_ID=$(read_value az network nat gateway show --name "$NAT_GATEWAY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "publicIpAddresses[0].id")
if [[ -n "$NAT_PUBLIC_IP_ID" ]]; then
	expect "the SKU of the NAT gateway's public IP address" "$(read_value az network public-ip show --ids "$NAT_PUBLIC_IP_ID" --query sku.name)" "Standard"
	expect "the allocation method of the NAT gateway's public IP address" "$(read_value az network public-ip show --ids "$NAT_PUBLIC_IP_ID" --query publicIPAllocationMethod)" "Static"
else
	echo "FAILED: the [$NAT_GATEWAY_NAME] NAT gateway has no public IP address"
	FAILED=1
fi
NSG_ID=$(read_value az network nsg show --name "$BACKEND_NSG_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query id)
SUBNET_NSG_ID=$(read_value az network vnet subnet show --name "$BACKEND_SUBNET_NAME" --vnet-name "$SERVER_VNET_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query networkSecurityGroup.id)
expect "the network security group of the [$BACKEND_SUBNET_NAME] subnet" "$(lower "$SUBNET_NSG_ID")" "$(lower "$NSG_ID")"
[[ -n "$NSG_ID" ]] || { echo "FAILED: the [$BACKEND_NSG_NAME] network security group does not exist"; FAILED=1; }
expect "the private link service network policies of the [$PRIVATE_LINK_SUBNET_NAME] subnet" \
	"$(read_value az network vnet subnet show --name "$PRIVATE_LINK_SUBNET_NAME" --vnet-name "$SERVER_VNET_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query privateLinkServiceNetworkPolicies)" "Disabled"

# The consumer's default subnet sends the client VM's outbound traffic, the Azure Monitor Agent's uploads, through its
# own NAT gateway
CLIENT_NAT_GATEWAY_ID=$(read_value az network nat gateway show --name "$CLIENT_NAT_GATEWAY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query id)
[[ -n "$CLIENT_NAT_GATEWAY_ID" ]] || { echo "FAILED: the [$CLIENT_NAT_GATEWAY_NAME] NAT gateway does not exist"; FAILED=1; }
expect "the NAT gateway of the [$CLIENT_SUBNET_NAME] subnet" \
	"$(lower "$(read_value az network vnet subnet show --name "$CLIENT_SUBNET_NAME" --vnet-name "$CLIENT_VNET_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query natGateway.id)")" "$(lower "${CLIENT_NAT_GATEWAY_ID:-no NAT gateway}")"

# 2. The two networks are not peered: the private endpoint is the only way from one to the other
expect "the number of peerings of the [$CLIENT_VNET_NAME] virtual network" \
	"$(read_value az network vnet peering list --vnet-name "$CLIENT_VNET_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "length(@)")" "0"

# 3. The three VMs run, none has a public IP address, and each lets its admin user sign in with the SSH key alone
for VM_NAME in "${WEB_VM_NAMES[@]}" "$CLIENT_VM_NAME"; do
	expect "the admin user of the [$VM_NAME] virtual machine" \
		"$(read_value az vm show --name "$VM_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query osProfile.adminUsername)" "$ADMIN_USERNAME"
	expect "the password authentication setting of the [$VM_NAME] virtual machine (disabled)" \
		"$(read_value az vm show --name "$VM_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query osProfile.linuxConfiguration.disablePasswordAuthentication)" "true"
	expect "the power state of the [$VM_NAME] virtual machine" \
		"$(read_value az vm get-instance-view --name "$VM_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "instanceView.statuses[?starts_with(code, 'PowerState/')].code | [0]")" "PowerState/running"
	expect "the public IP addresses of the [$VM_NAME] virtual machine" \
		"$(read_value az vm show --show-details --name "$VM_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query publicIps)" ""
done

# 4. The Custom Script Extension succeeded on each web VM, and the output of its command, which the instance view
# reports, names the VM it ran on
for WEB_VM_NAME in "${WEB_VM_NAMES[@]}"; do
	expect "the provisioning state of the [$CUSTOM_SCRIPT_EXTENSION_NAME] extension of the [$WEB_VM_NAME] virtual machine" \
		"$(read_value az vm extension show --name "$CUSTOM_SCRIPT_EXTENSION_NAME" --vm-name "$WEB_VM_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query provisioningState)" "Succeeded"
	CUSTOM_SCRIPT_MESSAGE=$(read_value az vm extension show --instance-view --name "$CUSTOM_SCRIPT_EXTENSION_NAME" --vm-name "$WEB_VM_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "instanceView.statuses[0].message")
	expect "the output of the [$CUSTOM_SCRIPT_EXTENSION_NAME] extension of the [$WEB_VM_NAME] virtual machine" \
		"$(grep -o 'Custom Script Extension ran on [^ ]*' <<<"$CUSTOM_SCRIPT_MESSAGE" || true)" "Custom Script Extension ran on $WEB_VM_NAME"
done

# 5. The frontend of the variant, with its private link resource
if [[ "$FRONTEND_TYPE" == "ApplicationGateway" ]]; then
	expect "the SKU of the [$APP_GATEWAY_NAME] application gateway" \
		"$(read_value az network application-gateway show --name "$APP_GATEWAY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query sku.tier)" "WAF_v2"
	expect "the provisioning state of the [$APP_GATEWAY_NAME] application gateway" \
		"$(read_value az network application-gateway show --name "$APP_GATEWAY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query provisioningState)" "Succeeded"
	expect "the operational state of the [$APP_GATEWAY_NAME] application gateway" \
		"$(read_value az network application-gateway show --name "$APP_GATEWAY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query operationalState)" "Running"
	WAF_POLICY_ID=$(read_value az network application-gateway waf-policy show --name "$WAF_POLICY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query id)
	GATEWAY_WAF_POLICY_ID=$(read_value az network application-gateway show --name "$APP_GATEWAY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query firewallPolicy.id)
	expect "the WAF policy of the [$APP_GATEWAY_NAME] application gateway" "$(lower "$GATEWAY_WAF_POLICY_ID")" "$(lower "$WAF_POLICY_ID")"
	expect "the mode of the [$WAF_POLICY_NAME] WAF policy" \
		"$(read_value az network application-gateway waf-policy show --name "$WAF_POLICY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query policySettings.mode)" "Prevention"
	expect "the number of private link configurations of the [$APP_GATEWAY_NAME] application gateway" \
		"$(read_value az network application-gateway show --name "$APP_GATEWAY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "length(privateLinkConfigurations)")" "1"
	expect "the number of backend addresses of the [$APP_GATEWAY_NAME] application gateway" \
		"$(read_value az network application-gateway show --name "$APP_GATEWAY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "length(backendAddressPools[0].backendAddresses)")" "${#WEB_VM_NAMES[@]}"
	PRIVATE_LINK_RESOURCE_ID=$(read_value az network application-gateway show --name "$APP_GATEWAY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query id)
else
	expect "the SKU of the [$LOAD_BALANCER_NAME] load balancer" \
		"$(read_value az network lb show --name "$LOAD_BALANCER_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query sku.name)" "Standard"
	expect "the subnet of the [$LOAD_BALANCER_NAME] load balancer's frontend" \
		"$(read_value az network lb show --name "$LOAD_BALANCER_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "frontendIPConfigurations[0].subnet.id" | sed 's#.*/##')" "$BACKEND_SUBNET_NAME"
	expect "the number of network interfaces in the [$LOAD_BALANCER_NAME] load balancer's backend pool" \
		"$(read_value az network lb show --name "$LOAD_BALANCER_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "length(backendAddressPools[0].backendIPConfigurations)")" "${#WEB_VM_NAMES[@]}"
	expect "the protocol of the [$LOAD_BALANCER_NAME] load balancer's health probe" \
		"$(read_value az network lb show --name "$LOAD_BALANCER_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "probes[0].protocol")" "Http"
	expect "the provisioning state of the [$PRIVATE_LINK_SERVICE_NAME] private link service" \
		"$(read_value az network private-link-service show --name "$PRIVATE_LINK_SERVICE_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query provisioningState)" "Succeeded"
	PRIVATE_LINK_RESOURCE_ID=$(read_value az network private-link-service show --name "$PRIVATE_LINK_SERVICE_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query id)
fi

# 6. The private endpoint targets that resource and its connection is approved
CONNECTED_RESOURCE_ID=$(read_value az network private-endpoint show --name "$PRIVATE_ENDPOINT_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "privateLinkServiceConnections[0].privateLinkServiceId")
expect "the resource the [$PRIVATE_ENDPOINT_NAME] private endpoint connects to" "$(lower "$CONNECTED_RESOURCE_ID")" "$(lower "$PRIVATE_LINK_RESOURCE_ID")"
expect "the state of the [$PRIVATE_ENDPOINT_NAME] private endpoint's connection" \
	"$(read_value az network private-endpoint show --name "$PRIVATE_ENDPOINT_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "privateLinkServiceConnections[0].privateLinkServiceConnectionState.status")" "Approved"
expect "the virtual network of the [$PRIVATE_ENDPOINT_NAME] private endpoint" \
	"$(read_value az network private-endpoint show --name "$PRIVATE_ENDPOINT_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query subnet.id | sed -E 's#.*/virtualNetworks/([^/]+)/.*#\1#')" "$CLIENT_VNET_NAME"

# 7. The private DNS zone is linked to the consumer's network, and its record names the private endpoint's address
PRIVATE_ENDPOINT_NIC_ID=$(read_value az network private-endpoint show --name "$PRIVATE_ENDPOINT_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "networkInterfaces[0].id")
PRIVATE_ENDPOINT_IP=""
if [[ -n "$PRIVATE_ENDPOINT_NIC_ID" ]]; then
	PRIVATE_ENDPOINT_IP=$(read_value az network nic show --ids "$PRIVATE_ENDPOINT_NIC_ID" --query "ipConfigurations[0].privateIPAddress")
fi
expect "the [$PRIVATE_DNS_RECORD_NAME] A record of the [$PRIVATE_DNS_ZONE_NAME] private DNS zone" \
	"$(read_value az network private-dns record-set a show --name "$PRIVATE_DNS_RECORD_NAME" --zone-name "$PRIVATE_DNS_ZONE_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "join(',', aRecords[].ipv4Address)")" "${PRIVATE_ENDPOINT_IP:-no address}"
expect "the virtual network linked to the [$PRIVATE_DNS_ZONE_NAME] private DNS zone" \
	"$(read_value az network private-dns link vnet list --zone-name "$PRIVATE_DNS_ZONE_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "[0].virtualNetwork.id" | sed 's#.*/##')" "$CLIENT_VNET_NAME"

# az network bastion comes from the bastion extension. Installed here rather than on first use, where the Azure CLI
# would ask for consent on a terminal and read_value would swallow the question.
if ! az extension show --name bastion --only-show-errors --output none &>/dev/null; then
	echo "Installing the [bastion] Azure CLI extension..."
	az extension add --name bastion --only-show-errors
fi

# 8. Azure Bastion, Standard with tunneling enabled, so the Azure CLI can open an SSH session to the client VM
expect "the SKU of the [$BASTION_NAME] bastion host" \
	"$(read_value az network bastion show --name "$BASTION_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query sku.name)" "Standard"
expect "the tunneling setting of the [$BASTION_NAME] bastion host" \
	"$(read_value az network bastion show --name "$BASTION_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query enableTunneling)" "true"
expect "the provisioning state of the [$BASTION_NAME] bastion host" \
	"$(read_value az network bastion show --name "$BASTION_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query provisioningState)" "Succeeded"

# az monitor data-collection comes from the monitor-control-service extension, installed here for the same reason
if ! az extension show --name monitor-control-service --only-show-errors --output none &>/dev/null; then
	echo "Installing the [monitor-control-service] Azure CLI extension..."
	az extension add --name monitor-control-service --only-show-errors
fi

# 9. Monitoring: the Log Analytics workspace, the data collection rule that sends Syslog and performance counters to it,
# and, on each VM, the agent's managed identity, the rule's association and the Azure Monitor Agent, which succeeded and
# signs in with that identity
expect "the SKU of the [$LOG_ANALYTICS_WORKSPACE_NAME] Log Analytics workspace" \
	"$(read_value az monitor log-analytics workspace show --workspace-name "$LOG_ANALYTICS_WORKSPACE_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query sku.name)" "PerGB2018"
expect "the provisioning state of the [$LOG_ANALYTICS_WORKSPACE_NAME] Log Analytics workspace" \
	"$(read_value az monitor log-analytics workspace show --workspace-name "$LOG_ANALYTICS_WORKSPACE_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query provisioningState)" "Succeeded"
WORKSPACE_ID=$(read_value az monitor log-analytics workspace show --workspace-name "$LOG_ANALYTICS_WORKSPACE_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query id)
IDENTITY_ID=$(read_value az identity show --name "$MONITOR_AGENT_IDENTITY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query id)
[[ -n "$IDENTITY_ID" ]] || { echo "FAILED: the [$MONITOR_AGENT_IDENTITY_NAME] managed identity does not exist"; FAILED=1; }
DATA_COLLECTION_RULE_ID=$(read_value az monitor data-collection rule show --name "$DATA_COLLECTION_RULE_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query id)
expect "the kind of the [$DATA_COLLECTION_RULE_NAME] data collection rule" \
	"$(read_value az monitor data-collection rule show --name "$DATA_COLLECTION_RULE_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query kind)" "Linux"
expect "the workspace the [$DATA_COLLECTION_RULE_NAME] data collection rule sends its data to" \
	"$(lower "$(read_value az monitor data-collection rule show --name "$DATA_COLLECTION_RULE_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "destinations.logAnalytics[0].workspaceResourceId")")" "$(lower "${WORKSPACE_ID:-no workspace}")"
expect "the streams of the [$DATA_COLLECTION_RULE_NAME] data collection rule" \
	"$(read_value az monitor data-collection rule show --name "$DATA_COLLECTION_RULE_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "join(',', sort(dataFlows[].streams[]))")" "Microsoft-Perf,Microsoft-Syslog"
for VM_NAME in "${WEB_VM_NAMES[@]}" "$CLIENT_VM_NAME"; do
	VM_ID=$(read_value az vm show --name "$VM_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query id)
	expect "whether the [$VM_NAME] virtual machine has the [$MONITOR_AGENT_IDENTITY_NAME] managed identity" \
		"$(lower "$(read_value az vm show --name "$VM_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query 'keys(identity.userAssignedIdentities || `{}`)')" | grep -cxF "$(lower "${IDENTITY_ID:-no identity}")")" "1"
	expect "the data collection rule associated with the [$VM_NAME] virtual machine" \
		"$(lower "$(read_value az monitor data-collection rule association list --resource "$VM_ID" --query "[?dataCollectionRuleId != null].dataCollectionRuleId | join(',', @)")")" "$(lower "${DATA_COLLECTION_RULE_ID:-no rule}")"
	expect "the provisioning state of the [$MONITOR_AGENT_EXTENSION_NAME] extension of the [$VM_NAME] virtual machine" \
		"$(read_value az vm extension show --name "$MONITOR_AGENT_EXTENSION_NAME" --vm-name "$VM_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query provisioningState)" "Succeeded"
	expect "the identity the [$MONITOR_AGENT_EXTENSION_NAME] extension of the [$VM_NAME] virtual machine signs in with" \
		"$(lower "$(read_value az vm extension show --name "$MONITOR_AGENT_EXTENSION_NAME" --vm-name "$VM_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query "settings.authentication.managedIdentity.\"identifier-value\"")")" "$(lower "${IDENTITY_ID:-no identity}")"
done

if [[ $FAILED -ne 0 ]]; then
	echo "Validation failed"
	exit 1
fi
echo "Validation succeeded"
