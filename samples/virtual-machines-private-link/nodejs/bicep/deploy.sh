#!/bin/bash
set -euo pipefail

# Variables
# Overridable so the same script deploys to the emulator and to real Azure. FRONTEND_TYPE picks what sits in front of
# the two web VMs: ApplicationGateway (default) or LoadBalancer.
#   PREFIX=pldemo SUFFIX=$RANDOM FRONTEND_TYPE=LoadBalancer bash deploy.sh
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
FRONTEND_TYPE="${FRONTEND_TYPE:-ApplicationGateway}"
LOCATION="${LOCATION:-westeurope}"
RESOURCE_GROUP_NAME="${PREFIX}-rg"
DEPLOYMENT_NAME='virtual-machines-private-link'
TEMPLATE='main.bicep'
PARAMETERS='main.bicepparam'
ADMIN_USERNAME='azureuser'
CURRENT_DIR="$(cd "$(dirname "$0")" && pwd)"
SSH_KEY_DIR="$CURRENT_DIR/../keys"
SSH_KEY_FILE="$SSH_KEY_DIR/${PREFIX}-${SUFFIX}-id_ed25519"

# Change the current directory to the script's directory
cd "$CURRENT_DIR"

if [[ "$FRONTEND_TYPE" != "ApplicationGateway" && "$FRONTEND_TYPE" != "LoadBalancer" ]]; then
	echo "FRONTEND_TYPE must be ApplicationGateway or LoadBalancer, not [$FRONTEND_TYPE]"
	exit 1
fi

# Get the current subscription
SUBSCRIPTION_NAME=$(az account show --query name --output tsv)
echo "Deploying the [$FRONTEND_TYPE] variant to the [$SUBSCRIPTION_NAME] subscription..."

# Check if the resource group already exists
echo "Checking if [$RESOURCE_GROUP_NAME] resource group actually exists in the [$SUBSCRIPTION_NAME] subscription..."
if ! az group show --name "$RESOURCE_GROUP_NAME" --only-show-errors --output none &>/dev/null; then
	echo "Creating [$RESOURCE_GROUP_NAME] resource group in the [$SUBSCRIPTION_NAME] subscription..."
	az group create \
		--name "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--tags environment=test iac=bicep \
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

# main.bicepparam reads these from the environment
SSH_PUBLIC_KEY="$(tr -d '\r\n' <"$SSH_KEY_FILE.pub")"
export PREFIX SUFFIX FRONTEND_TYPE SSH_PUBLIC_KEY

# Validate the Bicep template
echo "Validating the [$TEMPLATE] Bicep template..."
az deployment group validate \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--template-file "$TEMPLATE" \
	--parameters "$PARAMETERS" \
	--only-show-errors \
	--output none
echo "[$TEMPLATE] Bicep template successfully validated"

# Deploy the Bicep template. On Azure the Application Gateway and Azure Bastion take several minutes each.
echo "Deploying the [$TEMPLATE] Bicep template..."
az deployment group create \
	--name "$DEPLOYMENT_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--template-file "$TEMPLATE" \
	--parameters "$PARAMETERS" \
	--only-show-errors \
	--output none
echo "[$TEMPLATE] Bicep template successfully deployed"

# Each output is read back on its own rather than parsed out of the create's stdout: the Azure CLI can prefix that
# stdout with lines such as "Bicep CLI is already installed at ...", which is not JSON
deployment_output() {
	az deployment group show \
		--name "$DEPLOYMENT_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query "properties.outputs.$1.value" \
		--output tsv \
		--only-show-errors
}

APPLICATION_HOST=$(deployment_output applicationHost)
if [[ -z "$APPLICATION_HOST" ]]; then
	echo "The deployment returned no application host name. Exiting."
	exit 1
fi

echo "Deployment completed. From the client VM, the application answers at http://$APPLICATION_HOST/."
echo "Call it through Azure Bastion with:"
echo "  bash ../scripts/call-app.sh"
