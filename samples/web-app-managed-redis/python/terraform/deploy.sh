#!/bin/bash

# Variables
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
LOCATION="${LOCATION:-westeurope}"
CURRENT_DIR="$(cd "$(dirname "$0")" && pwd)"

# The web app reaches the Azure Managed Redis database with Microsoft Entra ID, as a managed identity the database's
# default access policy is assigned to: access keys authentication is disabled and no key appears anywhere.
# UserAssigned (the default) creates a user-assigned identity and assigns it to the web app; SystemAssigned enables the
# web app's own identity.
MANAGED_IDENTITY_TYPE="${MANAGED_IDENTITY_TYPE:-UserAssigned}"

case "$MANAGED_IDENTITY_TYPE" in
SystemAssigned | UserAssigned) ;;
*)
	echo "MANAGED_IDENTITY_TYPE must be SystemAssigned or UserAssigned, not [$MANAGED_IDENTITY_TYPE]."
	exit 1
	;;
esac

# Change the current directory to the script's directory
cd "$CURRENT_DIR" || exit

# Dual-target provider configuration. providers.tf hardcodes nothing: the azurerm provider reads its endpoints and the
# target subscription from the ARM_* environment variables exported here.
# - On both targets: the subscription and tenant of the active az account.
# - Only when the active az cloud is LocalStack: the emulator's metadata endpoint, taken from the az cloud registration
#   that `lstk az start-interception` created, so nothing is hardcoded here either.
ACTIVE_CLOUD=$(az cloud show --query name --output tsv --only-show-errors | tr -d '\r')
ARM_SUBSCRIPTION_ID=$(az account show --query id --output tsv --only-show-errors | tr -d '\r')
ARM_TENANT_ID=$(az account show --query tenantId --output tsv --only-show-errors | tr -d '\r')
export ARM_SUBSCRIPTION_ID ARM_TENANT_ID

if [[ $ACTIVE_CLOUD == "LocalStack" ]]; then
	RESOURCE_MANAGER_ENDPOINT=$(az cloud show --query endpoints.resourceManager --output tsv --only-show-errors | tr -d '\r')
	METADATA_HOSTNAME="${RESOURCE_MANAGER_ENDPOINT#https://}"
	export ARM_METADATA_HOSTNAME="${METADATA_HOSTNAME%/}"
	echo "Active cloud is [$ACTIVE_CLOUD]: Terraform targets the emulator at [$RESOURCE_MANAGER_ENDPOINT]"
else
	# Cleared rather than merely not set: a value inherited from an earlier emulator deployment in the same shell would
	# keep the provider doing metadata discovery against the emulator while the CLI is on Azure.
	unset ARM_METADATA_HOSTNAME
	echo "Active cloud is [$ACTIVE_CLOUD]: Terraform targets Azure subscription [$ARM_SUBSCRIPTION_ID]"
fi

echo "Initializing Terraform..."
terraform init -upgrade

# Run terraform plan and check for errors
echo "Planning Terraform deployment with a [$MANAGED_IDENTITY_TYPE] managed identity..."
terraform plan -out=tfplan \
	-var "prefix=$PREFIX" \
	-var "suffix=$SUFFIX" \
	-var "location=$LOCATION" \
	-var "managed_identity_type=$MANAGED_IDENTITY_TYPE"

if [[ $? != 0 ]]; then
	echo "Terraform plan failed. Exiting."
	exit 1
fi

# Apply the Terraform configuration
echo "Applying Terraform configuration..."
terraform apply -auto-approve tfplan

if [[ $? != 0 ]]; then
	echo "Terraform apply failed. Exiting."
	exit 1
fi

# Get the output values
RESOURCE_GROUP_NAME=$(terraform output -raw resource_group_name)
WEB_APP_NAME=$(terraform output -raw web_app_name)
REDIS_CLUSTER_NAME=$(terraform output -raw redis_cluster_name)
REDIS_HOSTNAME=$(terraform output -raw redis_hostname)
REDIS_PORT=$(terraform output -raw redis_port)
PRINCIPAL_ID=$(terraform output -raw principal_id)

# Check if output values are empty
if [[ -z "$WEB_APP_NAME" || -z "$REDIS_CLUSTER_NAME" ]]; then
	echo "Web App Name or Azure Managed Redis Cluster Name is empty. Exiting."
	exit 1
fi

echo "Deployment details:"
echo "- resourceGroupName: $RESOURCE_GROUP_NAME"
echo "- webAppName: $WEB_APP_NAME"
echo "- redisClusterName: $REDIS_CLUSTER_NAME"
echo "- redisEndpoint: $REDIS_HOSTNAME:$REDIS_PORT"
echo "- principalId of the [$MANAGED_IDENTITY_TYPE] managed identity: $PRINCIPAL_ID"

# The zip package is named after the web app, so deployments with different prefixes don't overwrite each other's
ZIPFILE="${WEB_APP_NAME}.zip"

# Change current directory to source folder
cd "../src" || exit

# Remove any existing zip package of the web app
if [ -f "$ZIPFILE" ]; then
	rm "$ZIPFILE"
fi

# Create the zip package of the web app
echo "Creating zip package of the web app..."
zip -r "$ZIPFILE" app.py redis_client.py gunicorn.conf.py static templates requirements.txt

# Deploy the web app
echo "Deploying web app [$WEB_APP_NAME] with zip file [$ZIPFILE]..."
# On Azure the deployment service can answer 504 Gateway Timeout while it warms up, or DeploymentInProgress while
# the build of the previous deployment still runs: the upload is tried again. The startup of the site isn't
# tracked: the tracking counted a failed start of the container that ran before the code was deployed, and
# reported a running site as failed after ten minutes; what calls the web app afterwards waits for it instead.
WEBAPP_DEPLOY_RETRY_COUNT="${WEBAPP_DEPLOY_RETRY_COUNT:-10}"
WEBAPP_DEPLOY_RETRY_SLEEP="${WEBAPP_DEPLOY_RETRY_SLEEP:-30}"
WEBAPP_DEPLOYED=0
for ATTEMPT in $(seq 1 "$WEBAPP_DEPLOY_RETRY_COUNT"); do
	if az webapp deploy \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--name "$WEB_APP_NAME" \
		--src-path "$ZIPFILE" \
		--type zip \
		--async true \
		--track-status false 1>/dev/null; then
		WEBAPP_DEPLOYED=1
		break
	fi
	if [ "$ATTEMPT" -lt "$WEBAPP_DEPLOY_RETRY_COUNT" ]; then
		echo "Attempt $ATTEMPT of $WEBAPP_DEPLOY_RETRY_COUNT to deploy web app [$WEB_APP_NAME] failed." \
			"Waiting [$WEBAPP_DEPLOY_RETRY_SLEEP] seconds before retry..."
		sleep "$WEBAPP_DEPLOY_RETRY_SLEEP"
	fi
done

if [ $WEBAPP_DEPLOYED -eq 1 ]; then
	echo "Web app [$WEB_APP_NAME] deployed successfully."
else
	echo "Failed to deploy web app [$WEB_APP_NAME]."
	exit 1
fi

# Remove the zip package of the web app
if [ -f "$ZIPFILE" ]; then
	rm "$ZIPFILE"
fi
