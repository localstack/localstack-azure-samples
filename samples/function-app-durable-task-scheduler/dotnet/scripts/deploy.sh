#!/bin/bash

# Variables
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
LOCATION='westeurope'
RESOURCE_GROUP_NAME="${PREFIX}-rg"
STORAGE_ACCOUNT_NAME="${PREFIX}storage${SUFFIX}"
APP_SERVICE_PLAN_NAME="${PREFIX}-app-service-plan-${SUFFIX}"
APP_SERVICE_PLAN_SKU="B1"
FUNCTION_APP_NAME="${PREFIX}-functionapp-${SUFFIX}"
SCHEDULER_NAME="${PREFIX}-scheduler-${SUFFIX}"
SCHEDULER_SKU="Consumption"
TASK_HUB_NAME="orders"
ROLE_NAME="Durable Task Data Contributor"
RUNTIME="dotnet-isolated"
RUNTIME_VERSION="10"
ZIPFILE="function_app.zip"
DEPLOY_RETRY_COUNT="${DEPLOY_RETRY_COUNT:-10}"
DEPLOY_RETRY_SLEEP="${DEPLOY_RETRY_SLEEP:-30}"
FUNCTIONS_RETRY_COUNT=30
FUNCTIONS_RETRY_SLEEP=10
FUNCTIONS_RESTART_ATTEMPT=12
CURRENT_DIR="$(cd "$(dirname "$0")" && pwd)"
SUBSCRIPTION_NAME=$(az account show --query name --output tsv)

# Change the current directory to the script's directory
cd "$CURRENT_DIR" || exit

# Install or upgrade the durabletask extension of the Azure CLI
echo "Installing the [durabletask] extension of the Azure CLI..."
az extension add \
	--name durabletask \
	--upgrade \
	--only-show-errors 1>/dev/null

if [[ $? == 0 ]]; then
	echo "[durabletask] extension of the Azure CLI successfully installed"
else
	echo "Failed to install the [durabletask] extension of the Azure CLI"
	exit 1
fi

# Create a resource group
echo "Checking if resource group [$RESOURCE_GROUP_NAME] exists in the subscription [$SUBSCRIPTION_NAME]..."
az group show --name $RESOURCE_GROUP_NAME &>/dev/null

if [[ $? != 0 ]]; then
	echo "No resource group [$RESOURCE_GROUP_NAME] exists in the subscription [$SUBSCRIPTION_NAME]"
	echo "Creating resource group [$RESOURCE_GROUP_NAME] in the subscription [$SUBSCRIPTION_NAME]..."

	# Create the resource group
	az group create \
		--name $RESOURCE_GROUP_NAME \
		--location $LOCATION \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "Resource group [$RESOURCE_GROUP_NAME] successfully created in the subscription [$SUBSCRIPTION_NAME]"
	else
		echo "Failed to create resource group [$RESOURCE_GROUP_NAME] in the subscription [$SUBSCRIPTION_NAME]"
		exit 1
	fi
else
	echo "Resource group [$RESOURCE_GROUP_NAME] already exists in the subscription [$SUBSCRIPTION_NAME]"
fi

# Create a storage account: the Functions host keeps its own state in it
echo "Checking if storage account [$STORAGE_ACCOUNT_NAME] exists in the resource group [$RESOURCE_GROUP_NAME]..."
az storage account show \
	--name $STORAGE_ACCOUNT_NAME \
	--resource-group $RESOURCE_GROUP_NAME &>/dev/null

if [[ $? != 0 ]]; then
	echo "No storage account [$STORAGE_ACCOUNT_NAME] exists in the [$RESOURCE_GROUP_NAME] resource group."
	echo "Creating storage account [$STORAGE_ACCOUNT_NAME] in the [$RESOURCE_GROUP_NAME] resource group..."
	az storage account create \
		--name $STORAGE_ACCOUNT_NAME \
		--location $LOCATION \
		--resource-group $RESOURCE_GROUP_NAME \
		--sku Standard_LRS \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "Storage account [$STORAGE_ACCOUNT_NAME] successfully created in the [$RESOURCE_GROUP_NAME] resource group."
	else
		echo "Failed to create storage account [$STORAGE_ACCOUNT_NAME] in the [$RESOURCE_GROUP_NAME] resource group."
		exit 1
	fi
else
	echo "Storage account [$STORAGE_ACCOUNT_NAME] already exists in the [$RESOURCE_GROUP_NAME] resource group."
fi

# Create a Durable Task Scheduler
echo "Checking if scheduler [$SCHEDULER_NAME] exists in the resource group [$RESOURCE_GROUP_NAME]..."
az durabletask scheduler show \
	--name $SCHEDULER_NAME \
	--resource-group $RESOURCE_GROUP_NAME &>/dev/null

if [[ $? != 0 ]]; then
	echo "No scheduler [$SCHEDULER_NAME] exists in the [$RESOURCE_GROUP_NAME] resource group."
	echo "Creating scheduler [$SCHEDULER_NAME] in the [$RESOURCE_GROUP_NAME] resource group..."
	az durabletask scheduler create \
		--name $SCHEDULER_NAME \
		--resource-group $RESOURCE_GROUP_NAME \
		--location $LOCATION \
		--ip-allowlist "[0.0.0.0/0]" \
		--sku-name $SCHEDULER_SKU \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "Scheduler [$SCHEDULER_NAME] successfully created in the [$RESOURCE_GROUP_NAME] resource group."
	else
		echo "Failed to create scheduler [$SCHEDULER_NAME] in the [$RESOURCE_GROUP_NAME] resource group."
		exit 1
	fi
else
	echo "Scheduler [$SCHEDULER_NAME] already exists in the [$RESOURCE_GROUP_NAME] resource group."
fi

# Create the task hub the function app keeps its orchestrations in
echo "Checking if task hub [$TASK_HUB_NAME] exists in the scheduler [$SCHEDULER_NAME]..."
az durabletask taskhub show \
	--name $TASK_HUB_NAME \
	--scheduler-name $SCHEDULER_NAME \
	--resource-group $RESOURCE_GROUP_NAME &>/dev/null

if [[ $? != 0 ]]; then
	echo "No task hub [$TASK_HUB_NAME] exists in the [$SCHEDULER_NAME] scheduler."
	echo "Creating task hub [$TASK_HUB_NAME] in the [$SCHEDULER_NAME] scheduler..."
	az durabletask taskhub create \
		--name $TASK_HUB_NAME \
		--scheduler-name $SCHEDULER_NAME \
		--resource-group $RESOURCE_GROUP_NAME \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "Task hub [$TASK_HUB_NAME] successfully created in the [$SCHEDULER_NAME] scheduler."
	else
		echo "Failed to create task hub [$TASK_HUB_NAME] in the [$SCHEDULER_NAME] scheduler."
		exit 1
	fi
else
	echo "Task hub [$TASK_HUB_NAME] already exists in the [$SCHEDULER_NAME] scheduler."
fi

# Retrieve the endpoint and the resource id of the scheduler
SCHEDULER_ENDPOINT=$(az durabletask scheduler show \
	--name $SCHEDULER_NAME \
	--resource-group $RESOURCE_GROUP_NAME \
	--query properties.endpoint \
	--output tsv \
	--only-show-errors 2>/dev/null)

if [[ -n $SCHEDULER_ENDPOINT ]]; then
	echo "Successfully retrieved the endpoint [$SCHEDULER_ENDPOINT] of the scheduler [$SCHEDULER_NAME]"
else
	echo "Failed to retrieve the endpoint of the scheduler [$SCHEDULER_NAME]"
	exit 1
fi

SCHEDULER_ID=$(az durabletask scheduler show \
	--name $SCHEDULER_NAME \
	--resource-group $RESOURCE_GROUP_NAME \
	--query id \
	--output tsv \
	--only-show-errors 2>/dev/null)

if [[ -n $SCHEDULER_ID ]]; then
	echo "Successfully retrieved the resource id [$SCHEDULER_ID] of the scheduler [$SCHEDULER_NAME]"
else
	echo "Failed to retrieve the resource id of the scheduler [$SCHEDULER_NAME]"
	exit 1
fi

# Create an App Service plan
echo "Checking if App Service plan [$APP_SERVICE_PLAN_NAME] exists in the resource group [$RESOURCE_GROUP_NAME]..."
az appservice plan show \
	--name $APP_SERVICE_PLAN_NAME \
	--resource-group $RESOURCE_GROUP_NAME &>/dev/null

if [[ $? != 0 ]]; then
	echo "No App Service plan [$APP_SERVICE_PLAN_NAME] exists in the [$RESOURCE_GROUP_NAME] resource group."
	echo "Creating App Service plan [$APP_SERVICE_PLAN_NAME] in the [$RESOURCE_GROUP_NAME] resource group..."
	az appservice plan create \
		--name $APP_SERVICE_PLAN_NAME \
		--resource-group $RESOURCE_GROUP_NAME \
		--location $LOCATION \
		--sku $APP_SERVICE_PLAN_SKU \
		--is-linux \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "App Service plan [$APP_SERVICE_PLAN_NAME] successfully created in the [$RESOURCE_GROUP_NAME] resource group."
	else
		echo "Failed to create App Service plan [$APP_SERVICE_PLAN_NAME] in the [$RESOURCE_GROUP_NAME] resource group."
		exit 1
	fi
else
	echo "App Service plan [$APP_SERVICE_PLAN_NAME] already exists in the [$RESOURCE_GROUP_NAME] resource group."
fi

# Create the function app with a system-assigned managed identity
echo "Checking if function app [$FUNCTION_APP_NAME] exists in the resource group [$RESOURCE_GROUP_NAME]..."
az functionapp show \
	--name $FUNCTION_APP_NAME \
	--resource-group $RESOURCE_GROUP_NAME &>/dev/null

if [[ $? != 0 ]]; then
	echo "No function app [$FUNCTION_APP_NAME] exists in the [$RESOURCE_GROUP_NAME] resource group."
	echo "Creating function app [$FUNCTION_APP_NAME] in the [$RESOURCE_GROUP_NAME] resource group..."
	az functionapp create \
		--name $FUNCTION_APP_NAME \
		--resource-group $RESOURCE_GROUP_NAME \
		--plan $APP_SERVICE_PLAN_NAME \
		--storage-account $STORAGE_ACCOUNT_NAME \
		--runtime $RUNTIME \
		--runtime-version $RUNTIME_VERSION \
		--functions-version 4 \
		--os-type linux \
		--assign-identity [system] \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "Function app [$FUNCTION_APP_NAME] successfully created in the [$RESOURCE_GROUP_NAME] resource group."
	else
		echo "Failed to create function app [$FUNCTION_APP_NAME] in the [$RESOURCE_GROUP_NAME] resource group."
		exit 1
	fi
else
	echo "Function app [$FUNCTION_APP_NAME] already exists in the [$RESOURCE_GROUP_NAME] resource group."
fi

# Retrieve the principal id of the system-assigned managed identity of the function app
PRINCIPAL_ID=$(az functionapp identity show \
	--name $FUNCTION_APP_NAME \
	--resource-group $RESOURCE_GROUP_NAME \
	--query principalId \
	--output tsv \
	--only-show-errors 2>/dev/null)

if [[ -n $PRINCIPAL_ID ]]; then
	echo "Successfully retrieved the principal id [$PRINCIPAL_ID] of the function app [$FUNCTION_APP_NAME]"
else
	echo "Failed to retrieve the principal id of the function app [$FUNCTION_APP_NAME]"
	exit 1
fi

# Assign the Durable Task Data Contributor role to the managed identity of the function app on the scheduler
echo "Checking if the [$ROLE_NAME] role is assigned to the function app [$FUNCTION_APP_NAME] on the scheduler [$SCHEDULER_NAME]..."
ASSIGNMENT_ID=$(az role assignment list \
	--assignee $PRINCIPAL_ID \
	--role "$ROLE_NAME" \
	--scope $SCHEDULER_ID \
	--query "[0].id" \
	--output tsv \
	--only-show-errors 2>/dev/null)

if [[ -z $ASSIGNMENT_ID ]]; then
	echo "Assigning the [$ROLE_NAME] role to the function app [$FUNCTION_APP_NAME] on the scheduler [$SCHEDULER_NAME]..."
	az role assignment create \
		--assignee-object-id $PRINCIPAL_ID \
		--assignee-principal-type ServicePrincipal \
		--role "$ROLE_NAME" \
		--scope $SCHEDULER_ID \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "[$ROLE_NAME] role successfully assigned to the function app [$FUNCTION_APP_NAME] on the scheduler [$SCHEDULER_NAME]"
	else
		echo "Failed to assign the [$ROLE_NAME] role to the function app [$FUNCTION_APP_NAME] on the scheduler [$SCHEDULER_NAME]"
		exit 1
	fi
else
	echo "The [$ROLE_NAME] role is already assigned to the function app [$FUNCTION_APP_NAME] on the scheduler [$SCHEDULER_NAME]"
fi

# Set the application settings the azureManaged storage provider reads
echo "Setting the application settings of the function app [$FUNCTION_APP_NAME]..."
az functionapp config appsettings set \
	--name $FUNCTION_APP_NAME \
	--resource-group $RESOURCE_GROUP_NAME \
	--settings \
	DURABLE_TASK_SCHEDULER_CONNECTION_STRING="Endpoint=${SCHEDULER_ENDPOINT};Authentication=ManagedIdentity" \
	TASKHUB_NAME=$TASK_HUB_NAME \
	--only-show-errors 1>/dev/null

if [[ $? == 0 ]]; then
	echo "Application settings of the function app [$FUNCTION_APP_NAME] successfully set"
else
	echo "Failed to set the application settings of the function app [$FUNCTION_APP_NAME]"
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

# Deploy the function app. On Azure the first deployment to a new function app can time out while its deployment site
# starts, so a failed attempt is retried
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
	echo "Function app [$FUNCTION_APP_NAME] successfully deployed."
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
