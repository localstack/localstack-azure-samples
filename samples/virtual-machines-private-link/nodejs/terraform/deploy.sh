#!/bin/bash
set -euo pipefail

# Variables
# Overridable so the same script deploys to the emulator and to real Azure. FRONTEND_TYPE picks what sits in front of
# the two web VMs: ApplicationGateway (default) or LoadBalancer.
#   PREFIX=pldemo SUFFIX=$RANDOM FRONTEND_TYPE=LoadBalancer bash deploy.sh
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
FRONTEND_TYPE="${FRONTEND_TYPE:-ApplicationGateway}"
VM_SIZE="${VM_SIZE:-Standard_B1s}"
LOCATION="${LOCATION:-westeurope}"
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

ENVIRONMENT_NAME=$(az account show --query environmentName --output tsv)
if [[ "$ENVIRONMENT_NAME" == "LocalStack" ]]; then
	# What points the azurerm provider at the emulator instead of the real Azure endpoints: the host and port of the
	# LocalStack cloud the Azure CLI is on (azure.localhost.localstack.cloud:4566 by default)
	ARM_METADATA_HOSTNAME=$(az cloud show --query endpoints.resourceManager --output tsv | sed -E 's#^https?://##; s#/+$##')
	export ARM_METADATA_HOSTNAME
	export ARM_SUBSCRIPTION_ID='00000000-0000-0000-0000-000000000000'
else
	# Cleared rather than merely not set: a value inherited from an earlier emulator deployment in
	# the same shell would keep the provider doing metadata discovery against LocalStack while the
	# CLI is on real Azure.
	unset ARM_METADATA_HOSTNAME
	# The pinned provider needs a subscription, and on real Azure it is whichever one the CLI is
	# logged in to.
	ARM_SUBSCRIPTION_ID=$(az account show --query id --output tsv)
	export ARM_SUBSCRIPTION_ID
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
SSH_PUBLIC_KEY="$(tr -d '\r\n' <"$SSH_KEY_FILE.pub")"

# Initialize Terraform
echo "Initializing Terraform..."
terraform init -upgrade

# Plan the deployment of the variant
echo "Planning the Terraform deployment of the [$FRONTEND_TYPE] variant..."
terraform plan -out=tfplan \
	-var "prefix=$PREFIX" \
	-var "suffix=$SUFFIX" \
	-var "location=$LOCATION" \
	-var "frontend_type=$FRONTEND_TYPE" \
	-var "vm_size=$VM_SIZE" \
	-var "admin_username=$ADMIN_USERNAME" \
	-var "ssh_public_key=$SSH_PUBLIC_KEY"

# Apply the Terraform configuration. On Azure the Application Gateway and Azure Bastion take several minutes each.
echo "Applying the Terraform configuration..."
terraform apply -auto-approve tfplan

APPLICATION_HOST=$(terraform output -raw application_host)
PRIVATE_ENDPOINT_IP=$(terraform output -raw private_endpoint_ip_address)
if [[ -z "$APPLICATION_HOST" || -z "$PRIVATE_ENDPOINT_IP" ]]; then
	echo "Terraform returned no application host name or private endpoint address. Exiting."
	exit 1
fi

echo "Deployment completed. From the client VM, the application answers at http://$APPLICATION_HOST/ ($PRIVATE_ENDPOINT_IP)."
echo "Call it through Azure Bastion with:"
echo "  bash ../scripts/call-app.sh"
