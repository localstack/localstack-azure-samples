#!/bin/bash

# Variables
TEMPLATE="main.bicep"
PARAMETERS="main.bicepparam"
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
RESOURCE_GROUP_NAME="${PREFIX}-rg"
LOCATION="westeurope"
VALIDATE_TEMPLATE=1
ZIPFILE="function_app.zip"
DEPLOY_RETRY_COUNT=3
DEPLOY_RETRY_SLEEP=30
CURRENT_DIR="$(cd "$(dirname "$0")" && pwd)"
SUBSCRIPTION_NAME=$(az account show --query name --output tsv)

# Change the current directory to the script's directory
cd "$CURRENT_DIR" || exit

# Validates if the resource group exists in the subscription, if not creates it
echo "Checking if resource group [$RESOURCE_GROUP_NAME] exists in the subscription [$SUBSCRIPTION_NAME]..."
az group show --name $RESOURCE_GROUP_NAME &>/dev/null

if [[ $? != 0 ]]; then
	echo "No resource group [$RESOURCE_GROUP_NAME] exists in the subscription [$SUBSCRIPTION_NAME]"
	echo "Creating resource group [$RESOURCE_GROUP_NAME] in the subscription [$SUBSCRIPTION_NAME]..."

	# Create the resource group
	az group create --name $RESOURCE_GROUP_NAME --location $LOCATION 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "Resource group [$RESOURCE_GROUP_NAME] successfully created in the subscription [$SUBSCRIPTION_NAME]"
	else
		echo "Failed to create resource group [$RESOURCE_GROUP_NAME] in the subscription [$SUBSCRIPTION_NAME]"
		exit 1
	fi
else
	echo "Resource group [$RESOURCE_GROUP_NAME] already exists in the subscription [$SUBSCRIPTION_NAME]"
fi

# Validates the Bicep template
if [[ $VALIDATE_TEMPLATE == 1 ]]; then
	echo "Validating Bicep template [$TEMPLATE]..."
	output=$(az deployment group validate \
		--resource-group $RESOURCE_GROUP_NAME \
		--template-file $TEMPLATE \
		--parameters $PARAMETERS \
		--parameters location=$LOCATION prefix="$PREFIX" suffix="$SUFFIX")

	if [[ $? == 0 ]]; then
		echo "Bicep template [$TEMPLATE] validation succeeded"
	else
		echo "Failed to validate Bicep template [$TEMPLATE]"
		echo "$output"
		exit 1
	fi
fi

# Deploy the Bicep template
echo "Deploying Bicep template [$TEMPLATE]..."
DEPLOYMENT_OUTPUTS=$(az deployment group create \
	--resource-group $RESOURCE_GROUP_NAME \
	--only-show-errors \
	--template-file $TEMPLATE \
	--parameters $PARAMETERS \
	--parameters location=$LOCATION prefix="$PREFIX" suffix="$SUFFIX" \
	--query 'properties.outputs' \
	--output json)

if [[ $? == 0 ]]; then
	echo "Bicep template [$TEMPLATE] deployed successfully. Outputs:"
	echo "$DEPLOYMENT_OUTPUTS" | jq .
	FUNCTION_APP_NAME=$(echo "$DEPLOYMENT_OUTPUTS" | jq -r '.functionAppName.value')
	SCHEDULER_NAME=$(echo "$DEPLOYMENT_OUTPUTS" | jq -r '.schedulerName.value')
	echo "Function App Name: $FUNCTION_APP_NAME"
	echo "Scheduler Name: $SCHEDULER_NAME"
else
	echo "Failed to deploy Bicep template [$TEMPLATE]"
	exit 1
fi

if [[ -z "$FUNCTION_APP_NAME" || -z "$SCHEDULER_NAME" ]]; then
	echo "Function App Name or Scheduler Name is empty. Exiting."
	exit 1
fi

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

# Remove the zip package and the published output
rm -rf publish $ZIPFILE
