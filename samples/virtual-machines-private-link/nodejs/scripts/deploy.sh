#!/bin/bash
set -euo pipefail

# Variables
# Overridable so the same script deploys to the emulator and to real Azure. FRONTEND_TYPE picks what sits in front of
# the two web VMs: an Application Gateway (WAF_v2) with a private link configuration, or a Standard internal load
# balancer with a private link service.
#   PREFIX=pldemo SUFFIX=$RANDOM FRONTEND_TYPE=LoadBalancer bash scripts/deploy.sh
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
FRONTEND_TYPE="${FRONTEND_TYPE:-ApplicationGateway}"
LOCATION="${LOCATION:-westeurope}"
RESOURCE_GROUP_NAME="${PREFIX}-rg"
SERVER_VNET_NAME="${PREFIX}-server-vnet-${SUFFIX}"
SERVER_VNET_ADDRESS_PREFIX='10.21.0.0/16'
APP_GATEWAY_SUBNET_NAME='AppGatewaySubnet'
APP_GATEWAY_SUBNET_PREFIX='10.21.0.0/24'
BACKEND_SUBNET_NAME='BackendSubnet'
BACKEND_SUBNET_PREFIX='10.21.1.0/24'
PRIVATE_LINK_SUBNET_NAME='PrivateLinkSubnet'
PRIVATE_LINK_SUBNET_PREFIX='10.21.2.0/24'
CLIENT_VNET_NAME="${PREFIX}-client-vnet-${SUFFIX}"
CLIENT_VNET_ADDRESS_PREFIX='10.22.0.0/16'
CLIENT_SUBNET_NAME='DefaultSubnet'
CLIENT_SUBNET_PREFIX='10.22.0.0/24'
BASTION_SUBNET_NAME='AzureBastionSubnet'
BASTION_SUBNET_PREFIX='10.22.1.0/26'
BACKEND_NSG_NAME="${PREFIX}-backend-nsg-${SUFFIX}"
NAT_GATEWAY_NAME="${PREFIX}-nat-gateway-${SUFFIX}"
NAT_GATEWAY_PUBLIC_IP_NAME="${PREFIX}-nat-gateway-pip-${SUFFIX}"
CLIENT_NAT_GATEWAY_NAME="${PREFIX}-client-nat-gateway-${SUFFIX}"
CLIENT_NAT_GATEWAY_PUBLIC_IP_NAME="${PREFIX}-client-nat-gateway-pip-${SUFFIX}"
WEB_VM_NAMES=("${PREFIX}-web-vm-1-${SUFFIX}" "${PREFIX}-web-vm-2-${SUFFIX}")
CLIENT_VM_NAME="${PREFIX}-client-vm-${SUFFIX}"
VM_IMAGE='Canonical:ubuntu-24_04-lts:server:latest'
VM_SIZE="${VM_SIZE:-Standard_B1s}"
VM_OS_DISK_SKU='Standard_LRS'
ADMIN_USERNAME='azureuser'
WAF_POLICY_NAME="${PREFIX}-waf-policy-${SUFFIX}"
WAF_RULE_SET_TYPE='Microsoft_DefaultRuleSet'
WAF_RULE_SET_VERSION='2.1'
APP_GATEWAY_NAME="${PREFIX}-app-gateway-${SUFFIX}"
APP_GATEWAY_PUBLIC_IP_NAME="${PREFIX}-app-gateway-pip-${SUFFIX}"
APP_GATEWAY_PRIVATE_LINK_NAME='private-link'
APP_GATEWAY_PROBE_NAME='http-probe'
LOAD_BALANCER_NAME="${PREFIX}-ilb-${SUFFIX}"
LOAD_BALANCER_FRONTEND_NAME='frontend'
LOAD_BALANCER_POOL_NAME='web-pool'
LOAD_BALANCER_PROBE_NAME='http-probe'
LOAD_BALANCER_RULE_NAME='http'
PRIVATE_LINK_SERVICE_NAME="${PREFIX}-pls-${SUFFIX}"
PRIVATE_ENDPOINT_NAME="${PREFIX}-private-endpoint-${SUFFIX}"
PRIVATE_ENDPOINT_CONNECTION_NAME="${PREFIX}-private-endpoint-connection-${SUFFIX}"
PRIVATE_DNS_ZONE_NAME="${PREFIX}.internal"
PRIVATE_DNS_RECORD_NAME='app'
PRIVATE_DNS_LINK_NAME="link-to-${CLIENT_VNET_NAME}"
BASTION_NAME="${PREFIX}-bastion-${SUFFIX}"
BASTION_PUBLIC_IP_NAME="${PREFIX}-bastion-pip-${SUFFIX}"
BASTION_SKU='Standard'
# The Custom Script Extension of the web VMs, for demonstration only: cloud-init already configures them
CUSTOM_SCRIPT_EXTENSION_NAME='custom-script'
CUSTOM_SCRIPT_TYPE='CustomScript'
CUSTOM_SCRIPT_PUBLISHER='Microsoft.Azure.Extensions'
CUSTOM_SCRIPT_VERSION='2.1'
# Monitoring: the Log Analytics workspace, the user-assigned managed identity the Azure Monitor Agent signs in with, the
# data collection rule that tells the agent what to collect, and the agent itself on every VM
LOG_ANALYTICS_WORKSPACE_NAME="${PREFIX}-log-analytics-${SUFFIX}"
LOG_ANALYTICS_SKU='PerGB2018'
LOG_ANALYTICS_RETENTION_DAYS=30
MONITOR_AGENT_IDENTITY_NAME="${PREFIX}-monitor-agent-identity-${SUFFIX}"
DATA_COLLECTION_RULE_NAME="${PREFIX}-vm-dcr-${SUFFIX}"
DATA_COLLECTION_RULE_ASSOCIATION_NAME="${DATA_COLLECTION_RULE_NAME}-association"
MONITOR_AGENT_EXTENSION_NAME='AzureMonitorLinuxAgent'
MONITOR_AGENT_TYPE='AzureMonitorLinuxAgent'
MONITOR_AGENT_PUBLISHER='Microsoft.Azure.Monitor'
# The major version, as Microsoft Learn's templates write it: with automatic minor version upgrades, Azure installs the
# newest 1.x version the region offers, and automatic upgrades keep it current
MONITOR_AGENT_VERSION='1.0'
HTTP_PORT=80
TAGS=(environment=test iac=az-cli)
CURRENT_DIR="$(cd "$(dirname "$0")" && pwd)"
SSH_KEY_DIR="$CURRENT_DIR/../keys"
SSH_KEY_FILE="$SSH_KEY_DIR/${PREFIX}-${SUFFIX}-id_ed25519"

# On Windows, Git Bash and MSYS2 shells pass a path such as /tmp/... unconverted to Windows programs
# (az, curl, jq, python, docker) when MSYS_NO_PATHCONV=1 is set, as the README asks. cygpath, which
# those shells provide, returns the C:/... form those programs can open; elsewhere the path is unchanged.
native_path() {
	if command -v cygpath >/dev/null 2>&1; then
		cygpath -m "$1"
	else
		echo "$1"
	fi
}

CLOUD_INIT_FILE="$(native_path "$CURRENT_DIR/../src/server/cloud-init.yaml")"
CLIENT_CLOUD_INIT_FILE="$(native_path "$CURRENT_DIR/../src/client/cloud-init.yaml")"
# The extension's protected settings: a command that writes a marker file and prints its line, which the extension's
# instance view reports (scripts/validate.sh checks it). Bicep and Terraform read the same file.
CUSTOM_SCRIPT_SETTINGS_FILE="$(native_path "$CURRENT_DIR/../src/server/custom-script-settings.json")"
# The data sources of the data collection rule (Syslog and performance counters), which Bicep and Terraform read too
DATA_SOURCES_FILE="$CURRENT_DIR/../src/monitoring/data-sources.json"

if [[ "$FRONTEND_TYPE" != "ApplicationGateway" && "$FRONTEND_TYPE" != "LoadBalancer" ]]; then
	echo "FRONTEND_TYPE must be ApplicationGateway or LoadBalancer, not [$FRONTEND_TYPE]"
	exit 1
fi

# Succeeds when the az command given (a show) finds the resource, quietly
resource_exists() {
	"$@" --only-show-errors --output none &>/dev/null
}

# Resource ids are case-insensitive, and Azure does not always return them in the case they were written in
lower() {
	echo "$1" | tr '[:upper:]' '[:lower:]'
}

# Get the current subscription
SUBSCRIPTION_NAME=$(az account show --query name --output tsv)
echo "Deploying the [$FRONTEND_TYPE] variant to the [$SUBSCRIPTION_NAME] subscription..."

# Check if the resource group already exists
echo "Checking if [$RESOURCE_GROUP_NAME] resource group actually exists in the [$SUBSCRIPTION_NAME] subscription..."
if ! resource_exists az group show --name "$RESOURCE_GROUP_NAME"; then
	echo "Creating [$RESOURCE_GROUP_NAME] resource group in the [$SUBSCRIPTION_NAME] subscription..."
	az group create \
		--name "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--tags "${TAGS[@]}" \
		--only-show-errors \
		--output none
	echo "[$RESOURCE_GROUP_NAME] resource group successfully created in the [$SUBSCRIPTION_NAME] subscription"
else
	echo "[$RESOURCE_GROUP_NAME] resource group already exists in the [$SUBSCRIPTION_NAME] subscription"
fi

# The SSH key pair of the VMs' admin user. scripts/call-app.sh signs in to the client VM with the private key through
# Azure Bastion; it is kept in the sample's keys folder, which git ignores, and scripts/cleanup.sh removes it.
if [[ ! -f "$SSH_KEY_FILE" ]]; then
	echo "Generating the SSH key pair [$SSH_KEY_FILE]..."
	mkdir -p "$SSH_KEY_DIR"
	ssh-keygen -q -t ed25519 -N "" -C "$ADMIN_USERNAME" -f "$SSH_KEY_FILE"
else
	echo "Reusing the SSH key pair [$SSH_KEY_FILE]"
fi
SSH_PUBLIC_KEY_FILE="$(native_path "$SSH_KEY_FILE.pub")"

# The network security group of the backend subnet. It lets HTTP in from the virtual network: the Application Gateway
# subnet, the private link configuration's or the private link service's NAT addresses, and the load balancer, whose
# health probes come from 168.63.129.16 and are let in by the default AllowAzureLoadBalancerInBound rule.
echo "Checking if [$BACKEND_NSG_NAME] network security group exists in the [$RESOURCE_GROUP_NAME] resource group..."
if ! resource_exists az network nsg show --name "$BACKEND_NSG_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Creating [$BACKEND_NSG_NAME] network security group..."
	az network nsg create \
		--name "$BACKEND_NSG_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--tags "${TAGS[@]}" \
		--only-show-errors \
		--output none
	echo "[$BACKEND_NSG_NAME] network security group successfully created"
else
	echo "[$BACKEND_NSG_NAME] network security group already exists"
fi

# Checked on its own, so a rerun adds it after a run that stopped right after the network security group
if ! resource_exists az network nsg rule show --nsg-name "$BACKEND_NSG_NAME" --name 'AllowHttpFromVirtualNetwork' --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Creating [AllowHttpFromVirtualNetwork] security rule..."
	az network nsg rule create \
		--nsg-name "$BACKEND_NSG_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--name 'AllowHttpFromVirtualNetwork' \
		--priority 100 \
		--direction Inbound \
		--access Allow \
		--protocol Tcp \
		--source-address-prefixes VirtualNetwork \
		--source-port-ranges '*' \
		--destination-address-prefixes '*' \
		--destination-port-ranges "$HTTP_PORT" \
		--only-show-errors \
		--output none
	echo "[AllowHttpFromVirtualNetwork] security rule successfully created"
fi

# A NAT gateway with a Standard static public IP address, for a subnet whose VMs have no public IP address of their own
# $1: the name of the NAT gateway
# $2: the name of its public IP address
create_nat_gateway() {
	local nat_gateway_name="$1" public_ip_name="$2"
	echo "Checking if [$nat_gateway_name] NAT gateway exists in the [$RESOURCE_GROUP_NAME] resource group..."
	if ! resource_exists az network nat gateway show --name "$nat_gateway_name" --resource-group "$RESOURCE_GROUP_NAME"; then
		echo "Creating [$public_ip_name] public IP address..."
		az network public-ip create \
			--name "$public_ip_name" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--location "$LOCATION" \
			--sku Standard \
			--allocation-method Static \
			--tags "${TAGS[@]}" \
			--only-show-errors \
			--output none
		echo "Creating [$nat_gateway_name] NAT gateway..."
		az network nat gateway create \
			--name "$nat_gateway_name" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--location "$LOCATION" \
			--public-ip-addresses "$public_ip_name" \
			--idle-timeout 4 \
			--tags "${TAGS[@]}" \
			--only-show-errors \
			--output none
		echo "[$nat_gateway_name] NAT gateway successfully created"
	else
		echo "[$nat_gateway_name] NAT gateway already exists"
	fi
}

# The NAT gateway of the backend subnet: the web VMs' outbound traffic (cloud-init's package installation and the Azure
# Monitor Agent's uploads) leaves through it
create_nat_gateway "$NAT_GATEWAY_NAME" "$NAT_GATEWAY_PUBLIC_IP_NAME"

# The NAT gateway of the consumer's default subnet: the client VM has no other way out, and its Azure Monitor Agent
# needs one to reach Azure Monitor. A NAT gateway serves the subnets of a single virtual network, so each network has its
# own.
create_nat_gateway "$CLIENT_NAT_GATEWAY_NAME" "$CLIENT_NAT_GATEWAY_PUBLIC_IP_NAME"

# The provider's virtual network: the backend subnet with the web VMs (and the load balancer's frontend), the Application
# Gateway's own subnet, and the subnet of the private link NAT addresses, whose private link service network policies are
# disabled, as a private link configuration and a private link service require
echo "Checking if [$SERVER_VNET_NAME] virtual network exists in the [$RESOURCE_GROUP_NAME] resource group..."
if ! resource_exists az network vnet show --name "$SERVER_VNET_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Creating [$SERVER_VNET_NAME] virtual network..."
	az network vnet create \
		--name "$SERVER_VNET_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--address-prefixes "$SERVER_VNET_ADDRESS_PREFIX" \
		--subnet-name "$BACKEND_SUBNET_NAME" \
		--subnet-prefixes "$BACKEND_SUBNET_PREFIX" \
		--tags "${TAGS[@]}" \
		--only-show-errors \
		--output none
	echo "[$SERVER_VNET_NAME] virtual network successfully created"
else
	echo "[$SERVER_VNET_NAME] virtual network already exists"
fi

echo "Associating the [$BACKEND_NSG_NAME] network security group and the [$NAT_GATEWAY_NAME] NAT gateway with the [$BACKEND_SUBNET_NAME] subnet..."
az network vnet subnet update \
	--name "$BACKEND_SUBNET_NAME" \
	--vnet-name "$SERVER_VNET_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--network-security-group "$BACKEND_NSG_NAME" \
	--nat-gateway "$NAT_GATEWAY_NAME" \
	--only-show-errors \
	--output none

if ! resource_exists az network vnet subnet show --name "$PRIVATE_LINK_SUBNET_NAME" --vnet-name "$SERVER_VNET_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Creating [$PRIVATE_LINK_SUBNET_NAME] subnet..."
	az network vnet subnet create \
		--name "$PRIVATE_LINK_SUBNET_NAME" \
		--vnet-name "$SERVER_VNET_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--address-prefixes "$PRIVATE_LINK_SUBNET_PREFIX" \
		--private-link-service-network-policies Disabled \
		--only-show-errors \
		--output none
	echo "[$PRIVATE_LINK_SUBNET_NAME] subnet successfully created"
fi

if [[ "$FRONTEND_TYPE" == "ApplicationGateway" ]] &&
	! resource_exists az network vnet subnet show --name "$APP_GATEWAY_SUBNET_NAME" --vnet-name "$SERVER_VNET_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Creating [$APP_GATEWAY_SUBNET_NAME] subnet..."
	az network vnet subnet create \
		--name "$APP_GATEWAY_SUBNET_NAME" \
		--vnet-name "$SERVER_VNET_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--address-prefixes "$APP_GATEWAY_SUBNET_PREFIX" \
		--only-show-errors \
		--output none
	echo "[$APP_GATEWAY_SUBNET_NAME] subnet successfully created"
fi

# The consumer's virtual network, not peered with the provider's: the client VM and the private endpoint share its
# default subnet, and Azure Bastion has its own
echo "Checking if [$CLIENT_VNET_NAME] virtual network exists in the [$RESOURCE_GROUP_NAME] resource group..."
if ! resource_exists az network vnet show --name "$CLIENT_VNET_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Creating [$CLIENT_VNET_NAME] virtual network..."
	az network vnet create \
		--name "$CLIENT_VNET_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--address-prefixes "$CLIENT_VNET_ADDRESS_PREFIX" \
		--subnet-name "$CLIENT_SUBNET_NAME" \
		--subnet-prefixes "$CLIENT_SUBNET_PREFIX" \
		--tags "${TAGS[@]}" \
		--only-show-errors \
		--output none
	echo "[$CLIENT_VNET_NAME] virtual network successfully created"
else
	echo "[$CLIENT_VNET_NAME] virtual network already exists"
fi

echo "Associating the [$CLIENT_NAT_GATEWAY_NAME] NAT gateway with the [$CLIENT_SUBNET_NAME] subnet..."
az network vnet subnet update \
	--name "$CLIENT_SUBNET_NAME" \
	--vnet-name "$CLIENT_VNET_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--nat-gateway "$CLIENT_NAT_GATEWAY_NAME" \
	--only-show-errors \
	--output none

# Checked on its own, so a rerun creates it after a run that stopped right after the virtual network
if ! resource_exists az network vnet subnet show --name "$BASTION_SUBNET_NAME" --vnet-name "$CLIENT_VNET_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Creating [$BASTION_SUBNET_NAME] subnet..."
	az network vnet subnet create \
		--name "$BASTION_SUBNET_NAME" \
		--vnet-name "$CLIENT_VNET_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--address-prefixes "$BASTION_SUBNET_PREFIX" \
		--only-show-errors \
		--output none
	echo "[$BASTION_SUBNET_NAME] subnet successfully created"
fi

# The Log Analytics workspace that receives the VMs' Syslog events, performance counters and heartbeats
echo "Checking if [$LOG_ANALYTICS_WORKSPACE_NAME] Log Analytics workspace exists in the [$RESOURCE_GROUP_NAME] resource group..."
if ! resource_exists az monitor log-analytics workspace show --workspace-name "$LOG_ANALYTICS_WORKSPACE_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Creating [$LOG_ANALYTICS_WORKSPACE_NAME] Log Analytics workspace..."
	az monitor log-analytics workspace create \
		--workspace-name "$LOG_ANALYTICS_WORKSPACE_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--sku "$LOG_ANALYTICS_SKU" \
		--retention-time "$LOG_ANALYTICS_RETENTION_DAYS" \
		--tags "${TAGS[@]}" \
		--only-show-errors \
		--output none
	echo "[$LOG_ANALYTICS_WORKSPACE_NAME] Log Analytics workspace successfully created"
else
	echo "[$LOG_ANALYTICS_WORKSPACE_NAME] Log Analytics workspace already exists"
fi
LOG_ANALYTICS_WORKSPACE_ID=$(az monitor log-analytics workspace show \
	--workspace-name "$LOG_ANALYTICS_WORKSPACE_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query id \
	--output tsv \
	--only-show-errors | tr -d '\r')

# The user-assigned managed identity of the Azure Monitor Agent. Every VM gets it, and the agent's settings name it, so
# the agent signs in with it to fetch the data collection rules associated with its VM and to send their data. It needs
# no role assignment: the association of a rule with the VM is what lets the agent use the rule.
echo "Checking if [$MONITOR_AGENT_IDENTITY_NAME] managed identity exists in the [$RESOURCE_GROUP_NAME] resource group..."
if ! resource_exists az identity show --name "$MONITOR_AGENT_IDENTITY_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Creating [$MONITOR_AGENT_IDENTITY_NAME] managed identity..."
	az identity create \
		--name "$MONITOR_AGENT_IDENTITY_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--tags "${TAGS[@]}" \
		--only-show-errors \
		--output none
	echo "[$MONITOR_AGENT_IDENTITY_NAME] managed identity successfully created"
else
	echo "[$MONITOR_AGENT_IDENTITY_NAME] managed identity already exists"
fi
MONITOR_AGENT_IDENTITY_ID=$(az identity show \
	--name "$MONITOR_AGENT_IDENTITY_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query id \
	--output tsv \
	--only-show-errors | tr -d '\r')
if [[ -z "$LOG_ANALYTICS_WORKSPACE_ID" || -z "$MONITOR_AGENT_IDENTITY_ID" ]]; then
	echo "Failed to retrieve the resource id of the [$LOG_ANALYTICS_WORKSPACE_NAME] workspace or of the [$MONITOR_AGENT_IDENTITY_NAME] managed identity"
	exit 1
fi

# az monitor data-collection comes from the monitor-control-service extension. Installed here rather than on first use,
# where the Azure CLI would ask for consent on a terminal and the question would go to /dev/null with the rest of the
# output.
if ! az extension show --name monitor-control-service --only-show-errors --output none &>/dev/null; then
	echo "Installing the [monitor-control-service] Azure CLI extension..."
	az extension add --name monitor-control-service --only-show-errors
fi

# The data collection rule for Linux: the data sources of src/monitoring/data-sources.json (Syslog events, and
# performance counters every 60 seconds) flow to the workspace as the Microsoft-Syslog and Microsoft-Perf streams.
# Created or updated on every run, so the rule follows the file. The Azure CLI reads the rule's properties from the rule
# file, and its kind and location from the command line.
DATA_COLLECTION_RULE_FILE="$(mktemp)"
trap 'rm -f "$DATA_COLLECTION_RULE_FILE"' EXIT
cat >"$DATA_COLLECTION_RULE_FILE" <<RULE
{
  "properties": {
    "description": "Syslog events and performance counters of the sample's Linux VMs",
    "dataSources": $(cat "$DATA_SOURCES_FILE"),
    "destinations": {
      "logAnalytics": [
        {
          "name": "workspace",
          "workspaceResourceId": "$LOG_ANALYTICS_WORKSPACE_ID"
        }
      ]
    },
    "dataFlows": [
      {
        "streams": ["Microsoft-Syslog", "Microsoft-Perf"],
        "destinations": ["workspace"]
      }
    ]
  }
}
RULE
echo "Creating or updating [$DATA_COLLECTION_RULE_NAME] data collection rule..."
az monitor data-collection rule create \
	--name "$DATA_COLLECTION_RULE_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--location "$LOCATION" \
	--kind Linux \
	--rule-file "$(native_path "$DATA_COLLECTION_RULE_FILE")" \
	--tags "${TAGS[@]}" \
	--only-show-errors \
	--output none
DATA_COLLECTION_RULE_ID=$(az monitor data-collection rule show \
	--name "$DATA_COLLECTION_RULE_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query id \
	--output tsv \
	--only-show-errors | tr -d '\r')
if [[ -z "$DATA_COLLECTION_RULE_ID" ]]; then
	echo "Failed to retrieve the resource id of the [$DATA_COLLECTION_RULE_NAME] data collection rule"
	exit 1
fi
echo "[$DATA_COLLECTION_RULE_NAME] data collection rule successfully created or updated"

# The two web VMs, without a public IP address or a network security group of their own (the subnet's applies). Their
# custom data is the cloud-init file that installs nginx and the Node.js app.
for WEB_VM_NAME in "${WEB_VM_NAMES[@]}"; do
	echo "Checking if [$WEB_VM_NAME] virtual machine exists in the [$RESOURCE_GROUP_NAME] resource group..."
	if ! resource_exists az vm show --name "$WEB_VM_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
		echo "Creating [$WEB_VM_NAME] virtual machine..."
		az vm create \
			--name "$WEB_VM_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--location "$LOCATION" \
			--image "$VM_IMAGE" \
			--size "$VM_SIZE" \
			--storage-sku "$VM_OS_DISK_SKU" \
			--vnet-name "$SERVER_VNET_NAME" \
			--subnet "$BACKEND_SUBNET_NAME" \
			--public-ip-address "" \
			--nsg "" \
			--admin-username "$ADMIN_USERNAME" \
			--ssh-key-values "$SSH_PUBLIC_KEY_FILE" \
			--custom-data "$CLOUD_INIT_FILE" \
			--assign-identity "$MONITOR_AGENT_IDENTITY_ID" \
			--tags "${TAGS[@]}" \
			--only-show-errors \
			--output none
		echo "[$WEB_VM_NAME] virtual machine successfully created"
	else
		echo "[$WEB_VM_NAME] virtual machine already exists"
	fi
done

# The Custom Script Extension (version 2) on each web VM, for demonstration only. The command goes in the protected
# settings, as Microsoft Learn recommends. A rerun leaves an extension that succeeded alone. The extension runs its
# command once per configuration, so one in any other state is removed and set again, as Microsoft Learn's "Rerun a VM
# extension" describes.
for WEB_VM_NAME in "${WEB_VM_NAMES[@]}"; do
	echo "Checking if the [$CUSTOM_SCRIPT_EXTENSION_NAME] extension succeeded on the [$WEB_VM_NAME] virtual machine..."
	CUSTOM_SCRIPT_STATE=$(az vm extension show \
		--name "$CUSTOM_SCRIPT_EXTENSION_NAME" \
		--vm-name "$WEB_VM_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query provisioningState \
		--output tsv \
		--only-show-errors 2>/dev/null | tr -d '\r' || true)
	if [[ "$CUSTOM_SCRIPT_STATE" != "Succeeded" ]]; then
		if [[ -n "$CUSTOM_SCRIPT_STATE" ]]; then
			echo "Removing the [$CUSTOM_SCRIPT_EXTENSION_NAME] extension in the [$CUSTOM_SCRIPT_STATE] state from the [$WEB_VM_NAME] virtual machine..."
			az vm extension delete \
				--name "$CUSTOM_SCRIPT_EXTENSION_NAME" \
				--vm-name "$WEB_VM_NAME" \
				--resource-group "$RESOURCE_GROUP_NAME" \
				--only-show-errors \
				--output none
		fi
		echo "Setting the [$CUSTOM_SCRIPT_EXTENSION_NAME] extension on the [$WEB_VM_NAME] virtual machine..."
		az vm extension set \
			--name "$CUSTOM_SCRIPT_TYPE" \
			--extension-instance-name "$CUSTOM_SCRIPT_EXTENSION_NAME" \
			--publisher "$CUSTOM_SCRIPT_PUBLISHER" \
			--version "$CUSTOM_SCRIPT_VERSION" \
			--vm-name "$WEB_VM_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--protected-settings "$CUSTOM_SCRIPT_SETTINGS_FILE" \
			--only-show-errors \
			--output none
		echo "[$CUSTOM_SCRIPT_EXTENSION_NAME] extension successfully set on the [$WEB_VM_NAME] virtual machine"
	else
		echo "[$CUSTOM_SCRIPT_EXTENSION_NAME] extension already succeeded on the [$WEB_VM_NAME] virtual machine"
	fi
done

# The client VM in the consumer's network, reached only through Azure Bastion. Its custom data makes sure the DNS tools
# (dig, nslookup and host) are installed.
echo "Checking if [$CLIENT_VM_NAME] virtual machine exists in the [$RESOURCE_GROUP_NAME] resource group..."
if ! resource_exists az vm show --name "$CLIENT_VM_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Creating [$CLIENT_VM_NAME] virtual machine..."
	az vm create \
		--name "$CLIENT_VM_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--image "$VM_IMAGE" \
		--size "$VM_SIZE" \
		--storage-sku "$VM_OS_DISK_SKU" \
		--vnet-name "$CLIENT_VNET_NAME" \
		--subnet "$CLIENT_SUBNET_NAME" \
		--public-ip-address "" \
		--nsg "" \
		--admin-username "$ADMIN_USERNAME" \
		--ssh-key-values "$SSH_PUBLIC_KEY_FILE" \
		--custom-data "$CLIENT_CLOUD_INIT_FILE" \
		--assign-identity "$MONITOR_AGENT_IDENTITY_ID" \
		--tags "${TAGS[@]}" \
		--only-show-errors \
		--output none
	echo "[$CLIENT_VM_NAME] virtual machine successfully created"
else
	echo "[$CLIENT_VM_NAME] virtual machine already exists"
fi

# The Azure Monitor Agent on the three VMs, and on each VM the association with the data collection rule that tells the
# agent what to collect and where to send it
MONITOR_AGENT_SETTINGS="{\"authentication\":{\"managedIdentity\":{\"identifier-name\":\"mi_res_id\",\"identifier-value\":\"$MONITOR_AGENT_IDENTITY_ID\"}}}"
MONITOR_AGENT_IDENTITY_ID_LOWER=$(lower "$MONITOR_AGENT_IDENTITY_ID")
for VM_NAME in "${WEB_VM_NAMES[@]}" "$CLIENT_VM_NAME"; do
	VM_ID=$(az vm show --name "$VM_NAME" --resource-group "$RESOURCE_GROUP_NAME" --query id --output tsv --only-show-errors | tr -d '\r')

	# az vm create gives a new VM the agent's identity; a VM an older version of this sample created gets it here
	ASSIGNED_IDENTITY_IDS=$(az vm show \
		--name "$VM_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query 'keys(identity.userAssignedIdentities || `{}`)' \
		--output tsv \
		--only-show-errors | tr -d '\r')
	if ! grep -qxF "$MONITOR_AGENT_IDENTITY_ID_LOWER" <<<"$(lower "$ASSIGNED_IDENTITY_IDS")"; then
		echo "Assigning the [$MONITOR_AGENT_IDENTITY_NAME] managed identity to the [$VM_NAME] virtual machine..."
		az vm identity assign \
			--name "$VM_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--identities "$MONITOR_AGENT_IDENTITY_ID" \
			--only-show-errors \
			--output none
	fi

	if ! resource_exists az monitor data-collection rule association show --name "$DATA_COLLECTION_RULE_ASSOCIATION_NAME" --resource "$VM_ID"; then
		echo "Associating the [$DATA_COLLECTION_RULE_NAME] data collection rule with the [$VM_NAME] virtual machine..."
		az monitor data-collection rule association create \
			--name "$DATA_COLLECTION_RULE_ASSOCIATION_NAME" \
			--rule-id "$DATA_COLLECTION_RULE_ID" \
			--resource "$VM_ID" \
			--only-show-errors \
			--output none
		echo "[$DATA_COLLECTION_RULE_NAME] data collection rule successfully associated with the [$VM_NAME] virtual machine"
	else
		echo "The [$DATA_COLLECTION_RULE_NAME] data collection rule is already associated with the [$VM_NAME] virtual machine"
	fi

	# The agent's settings name the identity it signs in with, by resource id. A rerun leaves an agent that succeeded with
	# that identity alone.
	MONITOR_AGENT_STATE=$(az vm extension show \
		--name "$MONITOR_AGENT_EXTENSION_NAME" \
		--vm-name "$VM_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query "join('|', [provisioningState, settings.authentication.managedIdentity.\"identifier-value\" || ''])" \
		--output tsv \
		--only-show-errors 2>/dev/null | tr -d '\r' || true)
	if [[ "$(lower "$MONITOR_AGENT_STATE")" != "succeeded|$MONITOR_AGENT_IDENTITY_ID_LOWER" ]]; then
		echo "Setting the [$MONITOR_AGENT_EXTENSION_NAME] extension on the [$VM_NAME] virtual machine..."
		az vm extension set \
			--name "$MONITOR_AGENT_TYPE" \
			--extension-instance-name "$MONITOR_AGENT_EXTENSION_NAME" \
			--publisher "$MONITOR_AGENT_PUBLISHER" \
			--version "$MONITOR_AGENT_VERSION" \
			--enable-auto-upgrade true \
			--vm-name "$VM_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--settings "$MONITOR_AGENT_SETTINGS" \
			--only-show-errors \
			--output none
		echo "[$MONITOR_AGENT_EXTENSION_NAME] extension successfully set on the [$VM_NAME] virtual machine"
	else
		echo "[$MONITOR_AGENT_EXTENSION_NAME] extension already succeeded on the [$VM_NAME] virtual machine"
	fi
done

if [[ "$FRONTEND_TYPE" == "ApplicationGateway" ]]; then
	# The WAF policy of the gateway, in prevention mode with Microsoft's default rule set
	echo "Checking if [$WAF_POLICY_NAME] WAF policy exists in the [$RESOURCE_GROUP_NAME] resource group..."
	if ! resource_exists az network application-gateway waf-policy show --name "$WAF_POLICY_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
		echo "Creating [$WAF_POLICY_NAME] WAF policy..."
		az network application-gateway waf-policy create \
			--name "$WAF_POLICY_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--location "$LOCATION" \
			--type "$WAF_RULE_SET_TYPE" \
			--version "$WAF_RULE_SET_VERSION" \
			--tags "${TAGS[@]}" \
			--only-show-errors \
			--output none
		echo "[$WAF_POLICY_NAME] WAF policy successfully created"
	else
		echo "[$WAF_POLICY_NAME] WAF policy already exists"
	fi
	# On every run, so a rerun reaches prevention mode even after a run that stopped right after the create
	az network application-gateway waf-policy policy-setting update \
		--policy-name "$WAF_POLICY_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--mode Prevention \
		--state Enabled \
		--only-show-errors \
		--output none

	# The gateway's backend pool lists the private IP addresses of the two web VMs, read from their network interfaces
	WEB_VM_IPS=()
	for WEB_VM_NAME in "${WEB_VM_NAMES[@]}"; do
		NIC_ID=$(az vm show \
			--name "$WEB_VM_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--query "networkProfile.networkInterfaces[0].id" \
			--output tsv \
			--only-show-errors)
		WEB_VM_IP=$(az network nic show \
			--ids "$NIC_ID" \
			--query "ipConfigurations[0].privateIPAddress" \
			--output tsv \
			--only-show-errors)
		if [[ -z "$WEB_VM_IP" ]]; then
			echo "Failed to retrieve the private IP address of the [$WEB_VM_NAME] virtual machine"
			exit 1
		fi
		WEB_VM_IPS+=("$WEB_VM_IP")
	done

	echo "Checking if [$APP_GATEWAY_NAME] application gateway exists in the [$RESOURCE_GROUP_NAME] resource group..."
	if ! resource_exists az network application-gateway show --name "$APP_GATEWAY_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
		echo "Creating [$APP_GATEWAY_PUBLIC_IP_NAME] public IP address..."
		az network public-ip create \
			--name "$APP_GATEWAY_PUBLIC_IP_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--location "$LOCATION" \
			--sku Standard \
			--allocation-method Static \
			--tags "${TAGS[@]}" \
			--only-show-errors \
			--output none

		# A v2 gateway outside a network-isolated deployment needs a public frontend IP configuration; its listener
		# serves the private link configuration too, so the application is reached from the consumer's network without
		# crossing the Internet
		echo "Creating [$APP_GATEWAY_NAME] application gateway (this takes several minutes on Azure)..."
		az network application-gateway create \
			--name "$APP_GATEWAY_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--location "$LOCATION" \
			--sku WAF_v2 \
			--capacity 1 \
			--priority 100 \
			--waf-policy "$WAF_POLICY_NAME" \
			--public-ip-address "$APP_GATEWAY_PUBLIC_IP_NAME" \
			--vnet-name "$SERVER_VNET_NAME" \
			--subnet "$APP_GATEWAY_SUBNET_NAME" \
			--servers "${WEB_VM_IPS[@]}" \
			--frontend-port "$HTTP_PORT" \
			--http-settings-port "$HTTP_PORT" \
			--http-settings-protocol Http \
			--tags "${TAGS[@]}" \
			--only-show-errors \
			--output none
		echo "[$APP_GATEWAY_NAME] application gateway successfully created"
	else
		echo "[$APP_GATEWAY_NAME] application gateway already exists"
	fi

	# A health probe on the web VMs' nginx, used by the gateway's backend HTTP settings
	if ! resource_exists az network application-gateway probe show --gateway-name "$APP_GATEWAY_NAME" --name "$APP_GATEWAY_PROBE_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
		echo "Creating [$APP_GATEWAY_PROBE_NAME] health probe..."
		az network application-gateway probe create \
			--gateway-name "$APP_GATEWAY_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--name "$APP_GATEWAY_PROBE_NAME" \
			--protocol Http \
			--host '127.0.0.1' \
			--path '/' \
			--interval 15 \
			--timeout 15 \
			--threshold 3 \
			--only-show-errors \
			--output none
	fi
	HTTP_SETTINGS_NAME=$(az network application-gateway http-settings list \
		--gateway-name "$APP_GATEWAY_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query "[0].name" \
		--output tsv \
		--only-show-errors)
	az network application-gateway http-settings update \
		--gateway-name "$APP_GATEWAY_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--name "$HTTP_SETTINGS_NAME" \
		--probe "$APP_GATEWAY_PROBE_NAME" \
		--only-show-errors \
		--output none

	# The private link configuration on the gateway's frontend IP configuration, with its NAT addresses in the private
	# link subnet. A private endpoint targets the gateway and names that frontend as its group id.
	FRONTEND_IP_CONFIGURATION_NAME=$(az network application-gateway frontend-ip list \
		--gateway-name "$APP_GATEWAY_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query "[0].name" \
		--output tsv \
		--only-show-errors)
	if [[ -z "$FRONTEND_IP_CONFIGURATION_NAME" ]]; then
		echo "Failed to retrieve the frontend IP configuration of the [$APP_GATEWAY_NAME] application gateway"
		exit 1
	fi
	if ! resource_exists az network application-gateway private-link show --gateway-name "$APP_GATEWAY_NAME" --name "$APP_GATEWAY_PRIVATE_LINK_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
		PRIVATE_LINK_SUBNET_ID=$(az network vnet subnet show \
			--name "$PRIVATE_LINK_SUBNET_NAME" \
			--vnet-name "$SERVER_VNET_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--query id \
			--output tsv \
			--only-show-errors)
		echo "Adding the [$APP_GATEWAY_PRIVATE_LINK_NAME] private link configuration to the [$FRONTEND_IP_CONFIGURATION_NAME] frontend IP configuration..."
		az network application-gateway private-link add \
			--gateway-name "$APP_GATEWAY_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--name "$APP_GATEWAY_PRIVATE_LINK_NAME" \
			--frontend-ip "$FRONTEND_IP_CONFIGURATION_NAME" \
			--subnet "$PRIVATE_LINK_SUBNET_ID" \
			--only-show-errors \
			--output none
		echo "[$APP_GATEWAY_PRIVATE_LINK_NAME] private link configuration successfully added"
	fi

	PRIVATE_LINK_RESOURCE_ID=$(az network application-gateway show \
		--name "$APP_GATEWAY_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query id \
		--output tsv \
		--only-show-errors)
	PRIVATE_ENDPOINT_GROUP_ID_ARGS=(--group-id "$FRONTEND_IP_CONFIGURATION_NAME")
else
	# The Standard internal load balancer: its frontend takes a private address of the backend subnet, an HTTP probe
	# checks nginx on each VM, and a rule spreads TCP port 80 over the pool, which the VMs' network interfaces join
	echo "Checking if [$LOAD_BALANCER_NAME] load balancer exists in the [$RESOURCE_GROUP_NAME] resource group..."
	if ! resource_exists az network lb show --name "$LOAD_BALANCER_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
		echo "Creating [$LOAD_BALANCER_NAME] internal load balancer..."
		az network lb create \
			--name "$LOAD_BALANCER_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--location "$LOCATION" \
			--sku Standard \
			--vnet-name "$SERVER_VNET_NAME" \
			--subnet "$BACKEND_SUBNET_NAME" \
			--frontend-ip-name "$LOAD_BALANCER_FRONTEND_NAME" \
			--backend-pool-name "$LOAD_BALANCER_POOL_NAME" \
			--tags "${TAGS[@]}" \
			--only-show-errors \
			--output none
		echo "[$LOAD_BALANCER_NAME] internal load balancer successfully created"
	else
		echo "[$LOAD_BALANCER_NAME] internal load balancer already exists"
	fi

	# The probe and the rule are checked on their own, so a rerun adds them after a run that stopped right after the
	# load balancer
	if ! resource_exists az network lb probe show --lb-name "$LOAD_BALANCER_NAME" --name "$LOAD_BALANCER_PROBE_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
		echo "Creating [$LOAD_BALANCER_PROBE_NAME] health probe..."
		az network lb probe create \
			--lb-name "$LOAD_BALANCER_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--name "$LOAD_BALANCER_PROBE_NAME" \
			--protocol Http \
			--port "$HTTP_PORT" \
			--path '/' \
			--interval 5 \
			--only-show-errors \
			--output none
		echo "[$LOAD_BALANCER_PROBE_NAME] health probe successfully created"
	fi
	if ! resource_exists az network lb rule show --lb-name "$LOAD_BALANCER_NAME" --name "$LOAD_BALANCER_RULE_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
		echo "Creating [$LOAD_BALANCER_RULE_NAME] load balancing rule..."
		az network lb rule create \
			--lb-name "$LOAD_BALANCER_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--name "$LOAD_BALANCER_RULE_NAME" \
			--protocol Tcp \
			--frontend-port "$HTTP_PORT" \
			--backend-port "$HTTP_PORT" \
			--frontend-ip-name "$LOAD_BALANCER_FRONTEND_NAME" \
			--backend-pool-name "$LOAD_BALANCER_POOL_NAME" \
			--probe-name "$LOAD_BALANCER_PROBE_NAME" \
			--only-show-errors \
			--output none
		echo "[$LOAD_BALANCER_RULE_NAME] load balancing rule successfully created"
	fi

	for WEB_VM_NAME in "${WEB_VM_NAMES[@]}"; do
		NIC_ID=$(az vm show \
			--name "$WEB_VM_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--query "networkProfile.networkInterfaces[0].id" \
			--output tsv \
			--only-show-errors)
		IP_CONFIGURATION_NAME=$(az network nic show \
			--ids "$NIC_ID" \
			--query "ipConfigurations[0].name" \
			--output tsv \
			--only-show-errors)
		echo "Adding the network interface of the [$WEB_VM_NAME] virtual machine to the [$LOAD_BALANCER_POOL_NAME] backend pool..."
		az network nic ip-config address-pool add \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--nic-name "${NIC_ID##*/}" \
			--ip-config-name "$IP_CONFIGURATION_NAME" \
			--lb-name "$LOAD_BALANCER_NAME" \
			--address-pool "$LOAD_BALANCER_POOL_NAME" \
			--only-show-errors \
			--output none
	done

	# The private link service on the load balancer's frontend, with its NAT address in the private link subnet
	echo "Checking if [$PRIVATE_LINK_SERVICE_NAME] private link service exists in the [$RESOURCE_GROUP_NAME] resource group..."
	if ! resource_exists az network private-link-service show --name "$PRIVATE_LINK_SERVICE_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
		echo "Creating [$PRIVATE_LINK_SERVICE_NAME] private link service..."
		az network private-link-service create \
			--name "$PRIVATE_LINK_SERVICE_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--location "$LOCATION" \
			--vnet-name "$SERVER_VNET_NAME" \
			--subnet "$PRIVATE_LINK_SUBNET_NAME" \
			--lb-name "$LOAD_BALANCER_NAME" \
			--lb-frontend-ip-configs "$LOAD_BALANCER_FRONTEND_NAME" \
			--tags "${TAGS[@]}" \
			--only-show-errors \
			--output none
		echo "[$PRIVATE_LINK_SERVICE_NAME] private link service successfully created"
	else
		echo "[$PRIVATE_LINK_SERVICE_NAME] private link service already exists"
	fi

	PRIVATE_LINK_RESOURCE_ID=$(az network private-link-service show \
		--name "$PRIVATE_LINK_SERVICE_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query id \
		--output tsv \
		--only-show-errors)
	# A private link service has no group ids: the endpoint targets the service itself
	PRIVATE_ENDPOINT_GROUP_ID_ARGS=()
fi

# The private endpoint in the consumer's network. Whoever runs this script can approve connections to the gateway or
# the private link service, so the connection is approved at once; a consumer without that permission would wait for
# the provider's approval, unless its subscription is on the private link service's auto-approval list.
echo "Checking if [$PRIVATE_ENDPOINT_NAME] private endpoint exists in the [$RESOURCE_GROUP_NAME] resource group..."
if ! resource_exists az network private-endpoint show --name "$PRIVATE_ENDPOINT_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Creating [$PRIVATE_ENDPOINT_NAME] private endpoint..."
	az network private-endpoint create \
		--name "$PRIVATE_ENDPOINT_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--vnet-name "$CLIENT_VNET_NAME" \
		--subnet "$CLIENT_SUBNET_NAME" \
		--private-connection-resource-id "$PRIVATE_LINK_RESOURCE_ID" \
		--connection-name "$PRIVATE_ENDPOINT_CONNECTION_NAME" \
		${PRIVATE_ENDPOINT_GROUP_ID_ARGS[@]+"${PRIVATE_ENDPOINT_GROUP_ID_ARGS[@]}"} \
		--tags "${TAGS[@]}" \
		--only-show-errors \
		--output none
	echo "[$PRIVATE_ENDPOINT_NAME] private endpoint successfully created"
else
	echo "[$PRIVATE_ENDPOINT_NAME] private endpoint already exists"
fi

# The private endpoint's address, read from its network interface
PRIVATE_ENDPOINT_NIC_ID=$(az network private-endpoint show \
	--name "$PRIVATE_ENDPOINT_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query "networkInterfaces[0].id" \
	--output tsv \
	--only-show-errors)
PRIVATE_ENDPOINT_IP=$(az network nic show \
	--ids "$PRIVATE_ENDPOINT_NIC_ID" \
	--query "ipConfigurations[0].privateIPAddress" \
	--output tsv \
	--only-show-errors)
if [[ -z "$PRIVATE_ENDPOINT_IP" ]]; then
	echo "Failed to retrieve the private IP address of the [$PRIVATE_ENDPOINT_NAME] private endpoint"
	exit 1
fi
echo "[$PRIVATE_ENDPOINT_NAME] private endpoint has the private IP address [$PRIVATE_ENDPOINT_IP]"

# A private DNS zone linked to the consumer's network, whose A record gives the application a name. Azure creates no
# record for a private endpoint to an Application Gateway or a private link service, so the record is added here.
echo "Checking if [$PRIVATE_DNS_ZONE_NAME] private DNS zone exists in the [$RESOURCE_GROUP_NAME] resource group..."
if ! resource_exists az network private-dns zone show --name "$PRIVATE_DNS_ZONE_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Creating [$PRIVATE_DNS_ZONE_NAME] private DNS zone..."
	az network private-dns zone create \
		--name "$PRIVATE_DNS_ZONE_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--tags "${TAGS[@]}" \
		--only-show-errors \
		--output none
	echo "[$PRIVATE_DNS_ZONE_NAME] private DNS zone successfully created"
else
	echo "[$PRIVATE_DNS_ZONE_NAME] private DNS zone already exists"
fi

if ! resource_exists az network private-dns link vnet show --name "$PRIVATE_DNS_LINK_NAME" --zone-name "$PRIVATE_DNS_ZONE_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Linking the [$PRIVATE_DNS_ZONE_NAME] private DNS zone to the [$CLIENT_VNET_NAME] virtual network..."
	az network private-dns link vnet create \
		--name "$PRIVATE_DNS_LINK_NAME" \
		--zone-name "$PRIVATE_DNS_ZONE_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--virtual-network "$CLIENT_VNET_NAME" \
		--registration-enabled false \
		--only-show-errors \
		--output none
fi

# The A record holds exactly the private endpoint's address: a re-run against a recreated endpoint replaces the old one
EXISTING_RECORD_IPS=$(az network private-dns record-set a show \
	--name "$PRIVATE_DNS_RECORD_NAME" \
	--zone-name "$PRIVATE_DNS_ZONE_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query "aRecords[].ipv4Address" \
	--output tsv \
	--only-show-errors 2>/dev/null || true)
EXISTING_RECORD_IPS=$(echo "$EXISTING_RECORD_IPS" | tr -d '\r')
if [[ "$EXISTING_RECORD_IPS" != "$PRIVATE_ENDPOINT_IP" ]]; then
	for EXISTING_RECORD_IP in $EXISTING_RECORD_IPS; do
		az network private-dns record-set a remove-record \
			--record-set-name "$PRIVATE_DNS_RECORD_NAME" \
			--zone-name "$PRIVATE_DNS_ZONE_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--ipv4-address "$EXISTING_RECORD_IP" \
			--keep-empty-record-set \
			--only-show-errors \
			--output none
	done
	echo "Adding the [$PRIVATE_DNS_RECORD_NAME] A record for [$PRIVATE_ENDPOINT_IP] to the [$PRIVATE_DNS_ZONE_NAME] private DNS zone..."
	az network private-dns record-set a add-record \
		--record-set-name "$PRIVATE_DNS_RECORD_NAME" \
		--zone-name "$PRIVATE_DNS_ZONE_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--ipv4-address "$PRIVATE_ENDPOINT_IP" \
		--only-show-errors \
		--output none
fi

# az network bastion comes from the bastion extension. Installed here rather than on first use, where the Azure CLI
# would ask for consent on a terminal and the question would go to /dev/null with the rest of the output.
if ! az extension show --name bastion --only-show-errors --output none &>/dev/null; then
	echo "Installing the [bastion] Azure CLI extension..."
	az extension add --name bastion --only-show-errors
fi

# Azure Bastion in the consumer's network. The Standard SKU with tunneling enabled lets the Azure CLI open an SSH
# session to the client VM (az network bastion ssh), which scripts/call-app.sh uses.
echo "Checking if [$BASTION_NAME] bastion host exists in the [$RESOURCE_GROUP_NAME] resource group..."
if ! resource_exists az network bastion show --name "$BASTION_NAME" --resource-group "$RESOURCE_GROUP_NAME"; then
	echo "Creating [$BASTION_PUBLIC_IP_NAME] public IP address..."
	az network public-ip create \
		--name "$BASTION_PUBLIC_IP_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--sku Standard \
		--allocation-method Static \
		--tags "${TAGS[@]}" \
		--only-show-errors \
		--output none
	echo "Creating [$BASTION_NAME] bastion host (this takes several minutes on Azure)..."
	az network bastion create \
		--name "$BASTION_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--vnet-name "$CLIENT_VNET_NAME" \
		--public-ip-address "$BASTION_PUBLIC_IP_NAME" \
		--sku "$BASTION_SKU" \
		--enable-tunneling true \
		--tags "${TAGS[@]}" \
		--only-show-errors \
		--output none
	echo "[$BASTION_NAME] bastion host successfully created"
else
	echo "[$BASTION_NAME] bastion host already exists"
fi

echo "Deployment completed. From the [$CLIENT_VM_NAME] virtual machine, the application answers at http://${PRIVATE_DNS_RECORD_NAME}.${PRIVATE_DNS_ZONE_NAME}/ ($PRIVATE_ENDPOINT_IP)."
echo "Call it through Azure Bastion with:"
echo "  bash scripts/call-app.sh"
