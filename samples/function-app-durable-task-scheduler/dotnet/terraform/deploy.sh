#!/bin/bash

# Variables
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
LOCATION='westeurope'
CURRENT_DIR="$(cd "$(dirname "$0")" && pwd)"
ZIPFILE="function_app.zip"
DEPLOY_RETRY_COUNT=3
DEPLOY_RETRY_SLEEP=30
FUNCTIONS_RETRY_COUNT=30
FUNCTIONS_RETRY_SLEEP=10
FUNCTIONS_RESTART_ATTEMPT=12

# Change the current directory to the script's directory
cd "$CURRENT_DIR" || exit

# Dual-target provider configuration. providers.tf hardcodes nothing: the azurerm and azapi providers read their
# endpoints and the target subscription from the ARM_* environment variables exported here.
# - On both targets: the subscription and tenant of the active az account, and the Azure CLI session for authentication.
# - Only when the active az cloud is LocalStack: the emulator's endpoints, taken from the az cloud registration that
#   `lstk az start-interception` created, so nothing is hardcoded here either.
ACTIVE_CLOUD=$(az cloud show --query name --output tsv --only-show-errors | tr -d '\r')
ARM_SUBSCRIPTION_ID=$(az account show --query id --output tsv --only-show-errors | tr -d '\r')
ARM_TENANT_ID=$(az account show --query tenantId --output tsv --only-show-errors | tr -d '\r')
export ARM_SUBSCRIPTION_ID ARM_TENANT_ID ARM_USE_CLI=true

if [[ $ACTIVE_CLOUD == "LocalStack" ]]; then
	ARM_RESOURCE_MANAGER_ENDPOINT=$(az cloud show --query endpoints.resourceManager --output tsv --only-show-errors | tr -d '\r')
	ARM_ACTIVE_DIRECTORY_AUTHORITY_HOST=$(az cloud show --query endpoints.activeDirectory --output tsv --only-show-errors | tr -d '\r')
	ARM_RESOURCE_MANAGER_AUDIENCE=$(az cloud show --query endpoints.activeDirectoryResourceId --output tsv --only-show-errors | tr -d '\r')
	METADATA_HOSTNAME="${ARM_RESOURCE_MANAGER_ENDPOINT#https://}"
	export ARM_METADATA_HOSTNAME="${METADATA_HOSTNAME%/}"
	export ARM_RESOURCE_MANAGER_ENDPOINT ARM_ACTIVE_DIRECTORY_AUTHORITY_HOST ARM_RESOURCE_MANAGER_AUDIENCE ARM_ENVIRONMENT=custom
	echo "Active cloud is [$ACTIVE_CLOUD]: Terraform targets the emulator at [$ARM_RESOURCE_MANAGER_ENDPOINT]"
else
	# Cleared rather than merely not set: values inherited from an earlier emulator deployment in the same shell would
	# keep the providers on the emulator while the CLI is on Azure.
	unset ARM_METADATA_HOSTNAME ARM_RESOURCE_MANAGER_ENDPOINT ARM_ACTIVE_DIRECTORY_AUTHORITY_HOST ARM_RESOURCE_MANAGER_AUDIENCE ARM_ENVIRONMENT
	echo "Active cloud is [$ACTIVE_CLOUD]: Terraform targets Azure subscription [$ARM_SUBSCRIPTION_ID]"
fi

echo "Initializing Terraform..."
terraform init -upgrade

if [[ $? != 0 ]]; then
	echo "Terraform init failed. Exiting."
	exit 1
fi

# Run terraform plan and check for errors
echo "Planning Terraform deployment..."
terraform plan -out=tfplan \
	-var "prefix=$PREFIX" \
	-var "suffix=$SUFFIX" \
	-var "location=$LOCATION"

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
FUNCTION_APP_NAME=$(terraform output -raw function_app_name)

# Print the variables
echo "Resource Group: $RESOURCE_GROUP_NAME"
echo "Function App: $FUNCTION_APP_NAME"
echo "Scheduler Endpoint: $(terraform output -raw scheduler_endpoint)"
echo "Task Hub Dashboard: $(terraform output -raw task_hub_dashboard_url)"

# Publish the function app and create the zip package of the published output
cd ../src/OrderFulfillment || exit
rm -rf publish $ZIPFILE
dotnet publish -c Release -o publish 1>/dev/null

if [[ $? == 0 ]]; then
	echo "Function app successfully published"
else
	echo "Failed to publish the function app"
	exit 1
fi

(cd publish && zip -r ../$ZIPFILE . 1>/dev/null)

# Deploy the function app using the zip file. On Azure the first deployment to a new function app can time out while
# its deployment site starts, so a failed attempt is retried
echo "Deploying function app [$FUNCTION_APP_NAME]..."
DEPLOYED=0
for ((ATTEMPT = 1; ATTEMPT <= DEPLOY_RETRY_COUNT; ATTEMPT++)); do
	az functionapp deployment source config-zip \
		--resource-group $RESOURCE_GROUP_NAME \
		--name $FUNCTION_APP_NAME \
		--src $ZIPFILE \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		DEPLOYED=1
		break
	fi

	if [[ $ATTEMPT -lt $DEPLOY_RETRY_COUNT ]]; then
		echo "Attempt $ATTEMPT of $DEPLOY_RETRY_COUNT to deploy function app [$FUNCTION_APP_NAME] failed. Waiting [$DEPLOY_RETRY_SLEEP] seconds before retry..."
		sleep $DEPLOY_RETRY_SLEEP
	fi
done

if [[ $DEPLOYED == 1 ]]; then
	echo "Function app [$FUNCTION_APP_NAME] deployed successfully."
else
	echo "Failed to deploy function app [$FUNCTION_APP_NAME]."
	exit 1
fi

# On Azure a function app can finish a deployment without loading the new package: it lists no functions and answers
# 404 on every route until it restarts. Wait until the app lists its functions, and restart it once if it doesn't
echo "Waiting for the [$FUNCTION_APP_NAME] function app to list its functions..."
LISTED=0
for ((ATTEMPT = 1; ATTEMPT <= FUNCTIONS_RETRY_COUNT; ATTEMPT++)); do
	FUNCTION_COUNT=$(az functionapp function list \
		--name $FUNCTION_APP_NAME \
		--resource-group $RESOURCE_GROUP_NAME \
		--query "length(@)" \
		--output tsv \
		--only-show-errors 2>/dev/null)

	if [[ $FUNCTION_COUNT =~ ^[1-9][0-9]*$ ]]; then
		LISTED=1
		break
	fi

	if [[ $ATTEMPT == "$FUNCTIONS_RESTART_ATTEMPT" ]]; then
		echo "The [$FUNCTION_APP_NAME] function app lists no functions after its deployment. Restarting it..."
		az functionapp restart \
			--name $FUNCTION_APP_NAME \
			--resource-group $RESOURCE_GROUP_NAME 1>/dev/null

		if [[ $? != 0 ]]; then
			echo "Failed to restart the [$FUNCTION_APP_NAME] function app"
			exit 1
		fi
	fi

	echo "Attempt $ATTEMPT of $FUNCTIONS_RETRY_COUNT: the [$FUNCTION_APP_NAME] function app lists no functions yet. Waiting [$FUNCTIONS_RETRY_SLEEP] seconds before retry..."
	sleep $FUNCTIONS_RETRY_SLEEP
done

if [[ $LISTED == 1 ]]; then
	echo "The [$FUNCTION_APP_NAME] function app lists its [$FUNCTION_COUNT] functions"
else
	echo "The [$FUNCTION_APP_NAME] function app lists no functions"
	exit 1
fi

# Remove the zip package and the published output
rm -rf publish $ZIPFILE
