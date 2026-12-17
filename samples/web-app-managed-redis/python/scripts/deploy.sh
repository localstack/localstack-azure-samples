#!/bin/bash


PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
LOCATION="${LOCATION:-westeurope}"
RESOURCE_GROUP_NAME="${PREFIX}-rg"
WEB_APP_NAME="${PREFIX}-webapp-redis-${SUFFIX}"
# The App Service plan and the Azure Managed Redis cluster are named after the web app
APP_SERVICE_PLAN_NAME="${WEB_APP_NAME}"
APP_SERVICE_PLAN_SKU="B1"
# A new App Service plan is created again until it exists, for up to five minutes (see where it is created)
APP_SERVICE_PLAN_RETRY_COUNT=10
APP_SERVICE_PLAN_RETRY_SLEEP=30
REDIS_CLUSTER_NAME="${WEB_APP_NAME}"
REDIS_SKU="Balanced_B0"
# The only database an Azure Managed Redis cluster has
REDIS_DATABASE_NAME='default'
LOG_ANALYTICS_NAME="${PREFIX}-log-analytics-${SUFFIX}"
APPLICATION_INSIGHTS_NAME="${PREFIX}-insights-${SUFFIX}"
DIAGNOSTIC_SETTINGS_NAME='default'
ZIPFILE="${WEB_APP_NAME}.zip"

# By default the web app reaches the Azure Managed Redis database with its primary access key, which it gets in the
# AZURE_REDIS_ACCESS_KEY app setting. Set MANAGED_IDENTITY_TYPE to SystemAssigned or UserAssigned to have it
# authenticate with Microsoft Entra ID instead, as a managed identity the database's default access policy is assigned
# to: access keys authentication is then disabled on the database, and the key appears nowhere.
MANAGED_IDENTITY_TYPE="${MANAGED_IDENTITY_TYPE:-None}"
MANAGED_IDENTITY_NAME="${PREFIX}-webapp-redis-identity-${SUFFIX}"
# The built-in access policy of an Azure Managed Redis database, which grants every command on every key. It is a
# policy of the database (an access policy assignment), not an Azure RBAC role.
REDIS_ACCESS_POLICY_NAME='default'
# An access policy is assigned to a managed identity right after the identity is created: the retries cover the time
# the new principal takes to replicate to Microsoft Entra ID
ACCESS_POLICY_ASSIGNMENT_RETRY_COUNT=5
ACCESS_POLICY_ASSIGNMENT_RETRY_SLEEP=10

case "$MANAGED_IDENTITY_TYPE" in
None) REDIS_ACCESS_KEYS_AUTHENTICATION='Enabled' ;;
SystemAssigned | UserAssigned) REDIS_ACCESS_KEYS_AUTHENTICATION='Disabled' ;;
*)
	echo "MANAGED_IDENTITY_TYPE must be None, SystemAssigned or UserAssigned, not [$MANAGED_IDENTITY_TYPE]."
	exit 1
	;;
esac

# run-samples.sh runs this script as `bash scripts/deploy.sh` from the sample root, so relative
# paths such as ../src must resolve against the script's own location, not the caller's directory.
CURRENT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$CURRENT_DIR" || exit

# Assign the default access policy of the Azure Managed Redis database to a principal, unless an assignment of it
# already exists. The assignment is named after the object id without its dashes: the name of an access policy
# assignment takes letters and digits only.
# $1: the object (principal) id of the managed identity
# $2: the description of the managed identity, used in messages
ensure_redis_access_policy_assignment() {
	local principal_id=$1
	local principal_description=$2
	local current attempt

	echo "Checking if the $principal_description has the [$REDIS_ACCESS_POLICY_NAME] access policy on the [$REDIS_CLUSTER_NAME] Azure Managed Redis database..."
	current=$(az redisenterprise database access-policy-assignment list \
		--cluster-name "$REDIS_CLUSTER_NAME" \
		--database-name "$REDIS_DATABASE_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query "length([?user.objectId=='$principal_id' && accessPolicyName=='$REDIS_ACCESS_POLICY_NAME'])" \
		--output tsv \
		--only-show-errors)

	if [[ $current -gt 0 ]]; then
		echo "The $principal_description already has the [$REDIS_ACCESS_POLICY_NAME] access policy on the [$REDIS_CLUSTER_NAME] Azure Managed Redis database"
		return 0
	fi

	echo "Assigning the [$REDIS_ACCESS_POLICY_NAME] access policy to the $principal_description on the [$REDIS_CLUSTER_NAME] Azure Managed Redis database..."
	for attempt in $(seq 1 "$ACCESS_POLICY_ASSIGNMENT_RETRY_COUNT"); do
		if az redisenterprise database access-policy-assignment create \
			--cluster-name "$REDIS_CLUSTER_NAME" \
			--database-name "$REDIS_DATABASE_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--access-policy-assignment-name "${principal_id//-/}" \
			--access-policy-name "$REDIS_ACCESS_POLICY_NAME" \
			--object-id "$principal_id" \
			--only-show-errors 1>/dev/null; then
			echo "[$REDIS_ACCESS_POLICY_NAME] access policy successfully assigned to the $principal_description on the [$REDIS_CLUSTER_NAME] Azure Managed Redis database"
			return 0
		fi

		if [ "$attempt" -lt "$ACCESS_POLICY_ASSIGNMENT_RETRY_COUNT" ]; then
			echo "Attempt $attempt of $ACCESS_POLICY_ASSIGNMENT_RETRY_COUNT to assign the access policy failed; retrying in $ACCESS_POLICY_ASSIGNMENT_RETRY_SLEEP seconds..."
			sleep "$ACCESS_POLICY_ASSIGNMENT_RETRY_SLEEP"
		fi
	done

	echo "Failed to assign the [$REDIS_ACCESS_POLICY_NAME] access policy to the $principal_description on the [$REDIS_CLUSTER_NAME] Azure Managed Redis database"
	exit 1
}

# Delete the access policy assignments of the Azure Managed Redis database whose object id is not the given one: those
# a previous run with another MANAGED_IDENTITY_TYPE made, which would otherwise keep that identity's access.
# $1: the object (principal) id whose assignment stays, or nothing, without a managed identity, to delete them all
remove_stale_redis_access_policy_assignments() {
	local principal_id=$1
	local stale_names name

	echo "Checking for access policy assignments of other principals on the [$REDIS_CLUSTER_NAME] Azure Managed Redis database..."
	if ! stale_names=$(az redisenterprise database access-policy-assignment list \
		--cluster-name "$REDIS_CLUSTER_NAME" \
		--database-name "$REDIS_DATABASE_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query "[?user.objectId!='$principal_id'].name" \
		--output tsv \
		--only-show-errors); then
		echo "Failed to list the access policy assignments of the [$REDIS_CLUSTER_NAME] Azure Managed Redis database"
		exit 1
	fi

	if [[ -z ${stale_names//[[:space:]]/} ]]; then
		echo "No access policy assignment of another principal exists on the [$REDIS_CLUSTER_NAME] Azure Managed Redis database"
		return 0
	fi

	# tr drops the carriage return the Azure CLI ends each line with on Windows
	for name in $(tr -d '\r' <<<"$stale_names"); do
		echo "Deleting the [$name] access policy assignment of another principal from the [$REDIS_CLUSTER_NAME] Azure Managed Redis database..."
		if az redisenterprise database access-policy-assignment delete \
			--cluster-name "$REDIS_CLUSTER_NAME" \
			--database-name "$REDIS_DATABASE_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--access-policy-assignment-name "$name" \
			--yes \
			--only-show-errors 1>/dev/null; then
			echo "[$name] access policy assignment successfully deleted from the [$REDIS_CLUSTER_NAME] Azure Managed Redis database"
		else
			echo "Failed to delete the [$name] access policy assignment from the [$REDIS_CLUSTER_NAME] Azure Managed Redis database"
			exit 1
		fi
	done
}

# Check whether the redisenterprise extension of the Azure CLI, which provides the az redisenterprise commands, is
# installed
echo "Checking if the [redisenterprise] extension of the Azure CLI is installed..."
az extension show --name redisenterprise --only-show-errors &>/dev/null

if [[ $? != 0 ]]; then
	echo "No [redisenterprise] extension of the Azure CLI is actually installed"
	echo "Installing the [redisenterprise] extension of the Azure CLI..."

	# Install the redisenterprise extension
	az extension add \
		--name redisenterprise \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "[redisenterprise] extension of the Azure CLI successfully installed"
	else
		echo "Failed to install the [redisenterprise] extension of the Azure CLI"
		exit 1
	fi
else
	echo "[redisenterprise] extension of the Azure CLI already installed"
fi

# Validates if the resource group exists in the subscription, if not creates it
echo "Checking if resource group [$RESOURCE_GROUP_NAME] exists..."
az group show --name $RESOURCE_GROUP_NAME &>/dev/null

if [[ $? != 0 ]]; then
	echo "No resource group [$RESOURCE_GROUP_NAME] exists"
	echo "Creating resource group [$RESOURCE_GROUP_NAME]..."

	# Create the resource group
	az group create \
		--name $RESOURCE_GROUP_NAME \
		--location $LOCATION \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "Resource group [$RESOURCE_GROUP_NAME] successfully created."
	else
		echo "Failed to create resource group [$RESOURCE_GROUP_NAME]."
		exit 1
	fi
else
	echo "Resource group [$RESOURCE_GROUP_NAME] already exists."
fi

# Check if the Log Analytics workspace already exists
echo "Checking if [$LOG_ANALYTICS_NAME] Log Analytics workspace already exists in the [$RESOURCE_GROUP_NAME] resource group..."
az monitor log-analytics workspace show \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--workspace-name "$LOG_ANALYTICS_NAME" \
	--only-show-errors &>/dev/null

if [[ $? != 0 ]]; then
	echo "No [$LOG_ANALYTICS_NAME] Log Analytics workspace actually exists in the [$RESOURCE_GROUP_NAME] resource group"
	echo "Creating [$LOG_ANALYTICS_NAME] Log Analytics workspace in the [$RESOURCE_GROUP_NAME] resource group..."

	# Create the Log Analytics workspace that receives the telemetry of Application Insights and the logs and metrics
	# of the diagnostic settings
	az monitor log-analytics workspace create \
		--name "$LOG_ANALYTICS_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--query-access "Enabled" \
		--retention-time 30 \
		--sku "PerGB2018" \
		--tags environment=test iac=az-cli \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "[$LOG_ANALYTICS_NAME] Log Analytics workspace successfully created in the [$RESOURCE_GROUP_NAME] resource group"
	else
		echo "Failed to create [$LOG_ANALYTICS_NAME] Log Analytics workspace in the [$RESOURCE_GROUP_NAME] resource group"
		exit 1
	fi
else
	echo "[$LOG_ANALYTICS_NAME] Log Analytics workspace already exists in the [$RESOURCE_GROUP_NAME] resource group"
fi

# Get the resource id of the Log Analytics workspace
LOG_ANALYTICS_ID=$(az monitor log-analytics workspace show \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--workspace-name "$LOG_ANALYTICS_NAME" \
	--query id \
	--output tsv \
	--only-show-errors)

if [[ -z $LOG_ANALYTICS_ID ]]; then
	echo "Failed to retrieve the resource id of the [$LOG_ANALYTICS_NAME] Log Analytics workspace"
	exit 1
fi

# Check if the Azure Managed Redis cluster already exists
echo "Checking if [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster exists in the [$RESOURCE_GROUP_NAME] resource group..."
if az redisenterprise show --resource-group "$RESOURCE_GROUP_NAME" --name "$REDIS_CLUSTER_NAME" --only-show-errors &>/dev/null; then
	echo "[$REDIS_CLUSTER_NAME] Azure Managed Redis cluster already exists in the [$RESOURCE_GROUP_NAME] resource group"
else
	# Create the Azure Managed Redis cluster with its default database. The database uses the Enterprise clustering
	# policy, which serves every key on one endpoint, so a client that is not cluster-aware reaches all of them; the
	# NoEviction policy keeps the activities when the memory runs out, rather than dropping some. Clients connect over
	# TLS (Encrypted).
	echo "Creating [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster in the [$RESOURCE_GROUP_NAME] resource group..."
	if az redisenterprise create \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--name "$REDIS_CLUSTER_NAME" \
		--location "$LOCATION" \
		--sku "$REDIS_SKU" \
		--minimum-tls-version "1.2" \
		--public-network-access "Enabled" \
		--client-protocol "Encrypted" \
		--clustering-policy "EnterpriseCluster" \
		--eviction-policy "NoEviction" \
		--access-keys-auth "$REDIS_ACCESS_KEYS_AUTHENTICATION" \
		--tags environment=test iac=az-cli \
		--only-show-errors 1>/dev/null; then
		echo "[$REDIS_CLUSTER_NAME] Azure Managed Redis cluster successfully created in the [$RESOURCE_GROUP_NAME] resource group"
	else
		echo "Failed to create [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster in the [$RESOURCE_GROUP_NAME] resource group"
		exit 1
	fi
fi

# Make sure that access keys authentication is enabled only when the web app uses the access key: a previous run with
# another MANAGED_IDENTITY_TYPE may have left it the other way
CURRENT_ACCESS_KEYS_AUTHENTICATION=$(az redisenterprise database show \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--cluster-name "$REDIS_CLUSTER_NAME" \
	--query accessKeysAuthentication \
	--output tsv \
	--only-show-errors | tr -d '\r')

if [[ $CURRENT_ACCESS_KEYS_AUTHENTICATION != "$REDIS_ACCESS_KEYS_AUTHENTICATION" ]]; then
	echo "Setting access keys authentication of the [$REDIS_CLUSTER_NAME] Azure Managed Redis database to [$REDIS_ACCESS_KEYS_AUTHENTICATION]..."
	if az redisenterprise database update \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--cluster-name "$REDIS_CLUSTER_NAME" \
		--access-keys-auth "$REDIS_ACCESS_KEYS_AUTHENTICATION" \
		--only-show-errors 1>/dev/null; then
		echo "Access keys authentication of the [$REDIS_CLUSTER_NAME] Azure Managed Redis database set to [$REDIS_ACCESS_KEYS_AUTHENTICATION]"
	else
		echo "Failed to set access keys authentication of the [$REDIS_CLUSTER_NAME] Azure Managed Redis database to [$REDIS_ACCESS_KEYS_AUTHENTICATION]"
		exit 1
	fi
else
	echo "Access keys authentication of the [$REDIS_CLUSTER_NAME] Azure Managed Redis database is already [$REDIS_ACCESS_KEYS_AUTHENTICATION]"
fi

# Get the host name and the resource id of the Azure Managed Redis cluster. tr turns the two lines into one, and drops
# the carriage return the Azure CLI ends each line with on Windows
read -r AZURE_REDIS_HOST REDIS_CLUSTER_ID < <(az redisenterprise show \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--name "$REDIS_CLUSTER_NAME" \
	--query "[hostName, id]" \
	--output tsv \
	--only-show-errors | tr -d '\r' | tr '\n' ' ')

# Get the port and the resource id of the database: Azure serves every database on port 10000, the LocalStack
# emulator on a port of its own, so the port is read rather than assumed
read -r AZURE_REDIS_PORT REDIS_DATABASE_ID < <(az redisenterprise database show \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--cluster-name "$REDIS_CLUSTER_NAME" \
	--query "[port, id]" \
	--output tsv \
	--only-show-errors | tr -d '\r' | tr '\n' ' ')

if [[ -n $AZURE_REDIS_HOST && -n $AZURE_REDIS_PORT && -n $REDIS_CLUSTER_ID && -n $REDIS_DATABASE_ID ]]; then
	echo "AZURE_REDIS_HOST set to $AZURE_REDIS_HOST, AZURE_REDIS_PORT set to $AZURE_REDIS_PORT"
else
	echo "Failed to retrieve the host name, the port and the resource ids of the [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster and its database"
	exit 1
fi

# Check whether the diagnostic settings for the Azure Managed Redis cluster already exist
echo "Checking if [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster already exist..."
az monitor diagnostic-settings show \
	--name "$DIAGNOSTIC_SETTINGS_NAME" \
	--resource "$REDIS_CLUSTER_ID" \
	--only-show-errors &>/dev/null

if [[ $? != 0 ]]; then
	echo "No [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster actually exist"
	echo "Creating [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster..."

	# Create the diagnostic settings for the cluster to send its platform metrics to the Log Analytics workspace
	az monitor diagnostic-settings create \
		--name "$DIAGNOSTIC_SETTINGS_NAME" \
		--resource "$REDIS_CLUSTER_ID" \
		--workspace "$LOG_ANALYTICS_NAME" \
		--metrics '[
			{"category": "AllMetrics", "enabled": true}
		]' \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "[$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster successfully created"
	else
		echo "Failed to create [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster"
		exit 1
	fi
else
	echo "[$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster already exist"
fi

# Check whether the diagnostic settings for the database already exist and send its logs to resource-specific tables
echo "Checking if [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$REDIS_DATABASE_NAME] database of the [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster already exist..."
REDIS_DATABASE_DESTINATION_TYPE=$(az monitor diagnostic-settings show \
	--name "$DIAGNOSTIC_SETTINGS_NAME" \
	--resource "$REDIS_DATABASE_ID" \
	--query logAnalyticsDestinationType \
	--output tsv \
	--only-show-errors 2>/dev/null)

if [[ $REDIS_DATABASE_DESTINATION_TYPE != "Dedicated" ]]; then
	echo "No [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$REDIS_DATABASE_NAME] database that send its logs to resource-specific tables actually exist"
	echo "Creating [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$REDIS_DATABASE_NAME] database of the [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster..."

	# Create the diagnostic settings for the database to send its connection audit logs (ConnectionEvents) to the Log
	# Analytics workspace, in the resource-specific table REDConnectionEvents rather than AzureDiagnostics
	az monitor diagnostic-settings create \
		--name "$DIAGNOSTIC_SETTINGS_NAME" \
		--resource "$REDIS_DATABASE_ID" \
		--workspace "$LOG_ANALYTICS_NAME" \
		--export-to-resource-specific true \
		--logs '[
			{"category": "ConnectionEvents", "enabled": true}
		]' \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "[$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$REDIS_DATABASE_NAME] database of the [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster successfully created"
	else
		echo "Failed to create [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$REDIS_DATABASE_NAME] database of the [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster"
		exit 1
	fi
else
	echo "[$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$REDIS_DATABASE_NAME] database of the [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster already exist"
fi

if [[ $MANAGED_IDENTITY_TYPE == "None" ]]; then
	# Retrieve the primary access key of the database
	echo "Retrieving the primary access key of the [$REDIS_CLUSTER_NAME] Azure Managed Redis database..."
	AZURE_REDIS_ACCESS_KEY=$(az redisenterprise database list-keys \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--cluster-name "$REDIS_CLUSTER_NAME" \
		--query "primaryKey" \
		--output tsv \
		--only-show-errors | tr -d '\r')

	if [[ -n $AZURE_REDIS_ACCESS_KEY ]]; then
		echo "Successfully retrieved the primary access key of the [$REDIS_CLUSTER_NAME] Azure Managed Redis database"
	else
		echo "Failed to retrieve the primary access key of the [$REDIS_CLUSTER_NAME] Azure Managed Redis database"
		exit 1
	fi
fi

if [[ $MANAGED_IDENTITY_TYPE == "UserAssigned" ]]; then
	# Create the user-assigned managed identity the web app authenticates as
	if az identity show --name "$MANAGED_IDENTITY_NAME" --resource-group "$RESOURCE_GROUP_NAME" --only-show-errors &>/dev/null; then
		echo "[$MANAGED_IDENTITY_NAME] managed identity already exists in the [$RESOURCE_GROUP_NAME] resource group"
	elif az identity create \
		--name "$MANAGED_IDENTITY_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--only-show-errors 1>/dev/null; then
		echo "[$MANAGED_IDENTITY_NAME] managed identity successfully created in the [$RESOURCE_GROUP_NAME] resource group"
	else
		echo "Failed to create [$MANAGED_IDENTITY_NAME] managed identity in the [$RESOURCE_GROUP_NAME] resource group"
		exit 1
	fi

	# tr turns the three lines into one, and drops the carriage return the Azure CLI ends each line with on Windows
	read -r IDENTITY_ID IDENTITY_CLIENT_ID IDENTITY_PRINCIPAL_ID < <(az identity show \
		--name "$MANAGED_IDENTITY_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query "[id, clientId, principalId]" \
		--output tsv \
		--only-show-errors | tr -d '\r' | tr '\n' ' ')

	if [[ -n $IDENTITY_PRINCIPAL_ID ]]; then
		echo "[$MANAGED_IDENTITY_NAME] managed identity: client id [$IDENTITY_CLIENT_ID], principal id [$IDENTITY_PRINCIPAL_ID]"
	else
		echo "Failed to retrieve the ids of the [$MANAGED_IDENTITY_NAME] managed identity"
		exit 1
	fi

	ensure_redis_access_policy_assignment "$IDENTITY_PRINCIPAL_ID" "[$MANAGED_IDENTITY_NAME] managed identity"
fi

if az appservice plan show --name "$APP_SERVICE_PLAN_NAME" --resource-group "$RESOURCE_GROUP_NAME" --only-show-errors &>/dev/null; then
	echo "App service plan [$APP_SERVICE_PLAN_NAME] already exists."
else
	# Create the App Service plan
	echo "Creating [$APP_SERVICE_PLAN_NAME] App Service plan in the [$RESOURCE_GROUP_NAME] resource group..."
	# On Azure the first App Service plan of a new resource group can fail after a minute while Azure still sets up its
	# hosting environment, which then refuses every retry for a while with "Cannot acquire exclusive lock to create or
	# update this server farm": the Azure CLI's own retries run out before that, so the script tries again, and stops as
	# soon as the plan exists
	for APP_SERVICE_PLAN_ATTEMPT in $(seq 1 "$APP_SERVICE_PLAN_RETRY_COUNT"); do
		if az appservice plan create \
			--name "$APP_SERVICE_PLAN_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--sku "$APP_SERVICE_PLAN_SKU" \
			--is-linux \
			--only-show-errors 1>/dev/null; then
			break
		fi

		if az appservice plan show --name "$APP_SERVICE_PLAN_NAME" --resource-group "$RESOURCE_GROUP_NAME" --only-show-errors &>/dev/null; then
			break
		fi

		if [[ $APP_SERVICE_PLAN_ATTEMPT -lt $APP_SERVICE_PLAN_RETRY_COUNT ]]; then
			echo "Attempt $APP_SERVICE_PLAN_ATTEMPT of $APP_SERVICE_PLAN_RETRY_COUNT to create the [$APP_SERVICE_PLAN_NAME] App Service plan failed; retrying in $APP_SERVICE_PLAN_RETRY_SLEEP seconds..."
			sleep "$APP_SERVICE_PLAN_RETRY_SLEEP"
		else
			echo "Failed to create [$APP_SERVICE_PLAN_NAME] App Service plan in the [$RESOURCE_GROUP_NAME] resource group"
			exit 1
		fi
	done
	echo "[$APP_SERVICE_PLAN_NAME] App Service plan successfully created in the [$RESOURCE_GROUP_NAME] resource group"
fi

if az webapp show --name "$WEB_APP_NAME" --resource-group "$RESOURCE_GROUP_NAME" --only-show-errors &>/dev/null; then
	echo "Web app [$WEB_APP_NAME] already exists."
else
	# Create the web app
	echo "Creating [$WEB_APP_NAME] web app in the [$RESOURCE_GROUP_NAME] resource group..."
	az webapp create \
		--name $WEB_APP_NAME \
		--resource-group $RESOURCE_GROUP_NAME \
		--plan $APP_SERVICE_PLAN_NAME \
		--runtime PYTHON:3.13 \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "[$WEB_APP_NAME] web app successfully created in the [$RESOURCE_GROUP_NAME] resource group"
	else
		echo "Failed to create [$WEB_APP_NAME] web app in the [$RESOURCE_GROUP_NAME] resource group"
		exit 1
	fi
fi

case "$MANAGED_IDENTITY_TYPE" in
SystemAssigned)
	# A system-assigned identity exists only once the web app does, so it is assigned the access policy here, well
	# before the code is deployed
	echo "Assigning a system-assigned managed identity to the [$WEB_APP_NAME] web app..."
	WEB_APP_PRINCIPAL_ID=$(az webapp identity assign \
		--name "$WEB_APP_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query principalId \
		--output tsv \
		--only-show-errors | tr -d '\r')

	if [[ -n $WEB_APP_PRINCIPAL_ID ]]; then
		echo "System-assigned managed identity of the [$WEB_APP_NAME] web app: principal id [$WEB_APP_PRINCIPAL_ID]"
	else
		echo "Failed to assign a system-assigned managed identity to the [$WEB_APP_NAME] web app"
		exit 1
	fi

	ensure_redis_access_policy_assignment "$WEB_APP_PRINCIPAL_ID" "system-assigned managed identity of the [$WEB_APP_NAME] web app"
	;;
UserAssigned)
	echo "Assigning the [$MANAGED_IDENTITY_NAME] managed identity to the [$WEB_APP_NAME] web app..."
	az webapp identity assign \
		--name "$WEB_APP_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--identities "$IDENTITY_ID" \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "[$MANAGED_IDENTITY_NAME] managed identity successfully assigned to the [$WEB_APP_NAME] web app"
	else
		echo "Failed to assign the [$MANAGED_IDENTITY_NAME] managed identity to the [$WEB_APP_NAME] web app"
		exit 1
	fi
	;;
esac

# The principal the database lets in: none without a managed identity, else the managed identity of the web app
case "$MANAGED_IDENTITY_TYPE" in
None) CURRENT_PRINCIPAL_ID='' ;;
SystemAssigned) CURRENT_PRINCIPAL_ID="$WEB_APP_PRINCIPAL_ID" ;;
UserAssigned) CURRENT_PRINCIPAL_ID="$IDENTITY_PRINCIPAL_ID" ;;
esac
remove_stale_redis_access_policy_assignments "$CURRENT_PRINCIPAL_ID"

# Check if the Application Insights component already exists
echo "Checking if [$APPLICATION_INSIGHTS_NAME] Application Insights component exists in the [$RESOURCE_GROUP_NAME] resource group..."
az monitor app-insights component show \
	--app "$APPLICATION_INSIGHTS_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--only-show-errors &>/dev/null

if [[ $? != 0 ]]; then
	echo "No [$APPLICATION_INSIGHTS_NAME] Application Insights component exists in the [$RESOURCE_GROUP_NAME] resource group."
	echo "Creating [$APPLICATION_INSIGHTS_NAME] Application Insights component in the [$RESOURCE_GROUP_NAME] resource group..."

	# Create a workspace-based Application Insights component that stores the telemetry of the web app in the Log
	# Analytics workspace
	az monitor app-insights component create \
		--app "$APPLICATION_INSIGHTS_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--location "$LOCATION" \
		--application-type web \
		--workspace "$LOG_ANALYTICS_NAME" \
		--tags environment=test iac=az-cli \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "[$APPLICATION_INSIGHTS_NAME] Application Insights component created successfully in the [$RESOURCE_GROUP_NAME] resource group."
	else
		echo "Failed to create [$APPLICATION_INSIGHTS_NAME] Application Insights component in the [$RESOURCE_GROUP_NAME] resource group."
		exit 1
	fi
else
	echo "[$APPLICATION_INSIGHTS_NAME] Application Insights component already exists in the [$RESOURCE_GROUP_NAME] resource group."
fi

# Get the connection string of the Application Insights component
echo "Getting the connection string of the [$APPLICATION_INSIGHTS_NAME] Application Insights component..."
APPLICATION_INSIGHTS_CONNECTION_STRING=$(az monitor app-insights component show \
	--app "$APPLICATION_INSIGHTS_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query connectionString \
	--output tsv \
	--only-show-errors)

if [[ -n $APPLICATION_INSIGHTS_CONNECTION_STRING ]]; then
	echo "Connection string of the [$APPLICATION_INSIGHTS_NAME] Application Insights component retrieved successfully."
else
	echo "Failed to retrieve the connection string of the [$APPLICATION_INSIGHTS_NAME] Application Insights component."
	exit 1
fi

# The credential the web app reaches the Azure Managed Redis database with: the access key, or nothing for a
# system-assigned identity, or the client id DefaultAzureCredential picks a user-assigned identity by
case "$MANAGED_IDENTITY_TYPE" in
None) REDIS_CREDENTIAL_SETTINGS=(AZURE_REDIS_ACCESS_KEY="$AZURE_REDIS_ACCESS_KEY") ;;
SystemAssigned) REDIS_CREDENTIAL_SETTINGS=() ;;
UserAssigned) REDIS_CREDENTIAL_SETTINGS=(AZURE_CLIENT_ID="$IDENTITY_CLIENT_ID") ;;
esac

# Set the application settings of the web app. The package holds the source code, so the deployment builds it:
# without SCM_DO_BUILD_DURING_DEPLOYMENT, az webapp deploy only copies the files and Azure serves its welcome page
echo "Setting the application settings of the [$WEB_APP_NAME] web app..."
az webapp config appsettings set \
	--resource-group $RESOURCE_GROUP_NAME \
	--name $WEB_APP_NAME \
	--settings SCM_DO_BUILD_DURING_DEPLOYMENT='true' \
	ENABLE_ORYX_BUILD='true' \
	AZURE_REDIS_HOST="$AZURE_REDIS_HOST" \
	AZURE_REDIS_PORT="$AZURE_REDIS_PORT" \
	"${REDIS_CREDENTIAL_SETTINGS[@]}" \
	APPLICATIONINSIGHTS_CONNECTION_STRING="$APPLICATION_INSIGHTS_CONNECTION_STRING" \
	--only-show-errors 1>/dev/null

if [[ $? == 0 ]]; then
	echo "Application settings of the [$WEB_APP_NAME] web app successfully set"
else
	echo "Failed to set the application settings of the [$WEB_APP_NAME] web app"
	exit 1
fi

# The credentials a previous run with another MANAGED_IDENTITY_TYPE left in the app settings, which the app would keep
# using: the access key of a run without a managed identity, and the client id of a user-assigned run, with which
# DefaultAzureCredential keeps picking the user-assigned identity over the system-assigned one
case "$MANAGED_IDENTITY_TYPE" in
None) STALE_CREDENTIAL_SETTINGS=() ;;
SystemAssigned) STALE_CREDENTIAL_SETTINGS=(AZURE_REDIS_ACCESS_KEY AZURE_CLIENT_ID) ;;
UserAssigned) STALE_CREDENTIAL_SETTINGS=(AZURE_REDIS_ACCESS_KEY) ;;
esac

if [[ ${#STALE_CREDENTIAL_SETTINGS[@]} -gt 0 ]]; then
	echo "Removing [${STALE_CREDENTIAL_SETTINGS[*]}] from the application settings of the [$WEB_APP_NAME] web app, if a previous run set them..."
	az webapp config appsettings delete \
		--resource-group $RESOURCE_GROUP_NAME \
		--name $WEB_APP_NAME \
		--setting-names "${STALE_CREDENTIAL_SETTINGS[@]}" \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "No [${STALE_CREDENTIAL_SETTINGS[*]}] is left in the application settings of the [$WEB_APP_NAME] web app"
	else
		echo "Failed to remove [${STALE_CREDENTIAL_SETTINGS[*]}] from the application settings of the [$WEB_APP_NAME] web app"
		exit 1
	fi
fi

# Print the names of the application settings of the web app, never their values, which can include the access key
echo "Names of the application settings of the [$WEB_APP_NAME] web app:"
az webapp config appsettings list \
	--resource-group $RESOURCE_GROUP_NAME \
	--name $WEB_APP_NAME \
	--query "[].name" \
	--output tsv

# Get the resource ids of the web app and of its App Service plan
WEB_APP_ID=$(az webapp show \
	--name "$WEB_APP_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query id \
	--output tsv \
	--only-show-errors)
APP_SERVICE_PLAN_ID=$(az appservice plan show \
	--name "$APP_SERVICE_PLAN_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query id \
	--output tsv \
	--only-show-errors)

if [[ -z $WEB_APP_ID || -z $APP_SERVICE_PLAN_ID ]]; then
	echo "Failed to retrieve the resource ids of the [$WEB_APP_NAME] web app and of its App Service plan"
	exit 1
fi

# Check whether the diagnostic settings for the web app already exist
echo "Checking if [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$WEB_APP_NAME] web app already exist..."
az monitor diagnostic-settings show \
	--name "$DIAGNOSTIC_SETTINGS_NAME" \
	--resource "$WEB_APP_ID" \
	--only-show-errors &>/dev/null

if [[ $? != 0 ]]; then
	echo "No [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$WEB_APP_NAME] web app actually exist"
	echo "Creating [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$WEB_APP_NAME] web app..."

	# Create the diagnostic settings for the web app to send its logs and metrics to the Log Analytics workspace
	az monitor diagnostic-settings create \
		--name "$DIAGNOSTIC_SETTINGS_NAME" \
		--resource "$WEB_APP_ID" \
		--workspace "$LOG_ANALYTICS_NAME" \
		--logs '[
			{"category": "AppServiceHTTPLogs", "enabled": true},
			{"category": "AppServiceConsoleLogs", "enabled": true},
			{"category": "AppServiceAppLogs", "enabled": true},
			{"category": "AppServiceAuditLogs", "enabled": true},
			{"category": "AppServiceIPSecAuditLogs", "enabled": true},
			{"category": "AppServicePlatformLogs", "enabled": true},
			{"category": "AppServiceAuthenticationLogs", "enabled": true}
		]' \
		--metrics '[
			{"category": "AllMetrics", "enabled": true}
		]' \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "[$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$WEB_APP_NAME] web app successfully created"
	else
		echo "Failed to create [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$WEB_APP_NAME] web app"
		exit 1
	fi
else
	echo "[$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$WEB_APP_NAME] web app already exist"
fi

# Check whether the diagnostic settings for the App Service plan already exist
echo "Checking if [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$APP_SERVICE_PLAN_NAME] App Service plan already exist..."
az monitor diagnostic-settings show \
	--name "$DIAGNOSTIC_SETTINGS_NAME" \
	--resource "$APP_SERVICE_PLAN_ID" \
	--only-show-errors &>/dev/null

if [[ $? != 0 ]]; then
	echo "No [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$APP_SERVICE_PLAN_NAME] App Service plan actually exist"
	echo "Creating [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$APP_SERVICE_PLAN_NAME] App Service plan..."

	# Create the diagnostic settings for the App Service plan to send its metrics to the Log Analytics workspace
	az monitor diagnostic-settings create \
		--name "$DIAGNOSTIC_SETTINGS_NAME" \
		--resource "$APP_SERVICE_PLAN_ID" \
		--workspace "$LOG_ANALYTICS_NAME" \
		--metrics '[
			{"category": "AllMetrics", "enabled": true}
		]' \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "[$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$APP_SERVICE_PLAN_NAME] App Service plan successfully created"
	else
		echo "Failed to create [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$APP_SERVICE_PLAN_NAME] App Service plan"
		exit 1
	fi
else
	echo "[$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$APP_SERVICE_PLAN_NAME] App Service plan already exist"
fi

# Check whether the diagnostic settings for the Log Analytics workspace already exist
echo "Checking if [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$LOG_ANALYTICS_NAME] Log Analytics workspace already exist..."
az monitor diagnostic-settings show \
	--name "$DIAGNOSTIC_SETTINGS_NAME" \
	--resource "$LOG_ANALYTICS_ID" \
	--only-show-errors &>/dev/null

if [[ $? != 0 ]]; then
	echo "No [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$LOG_ANALYTICS_NAME] Log Analytics workspace actually exist"
	echo "Creating [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$LOG_ANALYTICS_NAME] Log Analytics workspace..."

	# Create the diagnostic settings that send the audit records of the queries run on the workspace (LAQueryLogs) and its platform metrics to the workspace itself
	az monitor diagnostic-settings create \
		--name "$DIAGNOSTIC_SETTINGS_NAME" \
		--resource "$LOG_ANALYTICS_ID" \
		--workspace "$LOG_ANALYTICS_NAME" \
		--logs '[
			{"category": "Audit", "enabled": true}
		]' \
		--metrics '[
			{"category": "AllMetrics", "enabled": true}
		]' \
		--only-show-errors 1>/dev/null

	if [[ $? == 0 ]]; then
		echo "[$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$LOG_ANALYTICS_NAME] Log Analytics workspace successfully created"
	else
		echo "Failed to create [$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$LOG_ANALYTICS_NAME] Log Analytics workspace"
		exit 1
	fi
else
	echo "[$DIAGNOSTIC_SETTINGS_NAME] diagnostic settings for the [$LOG_ANALYTICS_NAME] Log Analytics workspace already exist"
fi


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
echo "Using az webapp deploy command for LocalStack emulator environment."
# On Azure the deployment service can answer 504 Gateway Timeout while it warms up, or DeploymentInProgress while
# the build of the previous deployment still runs: the upload is tried again. The startup of the site isn't
# tracked: the tracking counted a failed start of the container that ran before the code was deployed, and
# reported a running site as failed after ten minutes; what calls the web app afterwards waits for it instead.
WEBAPP_DEPLOY_RETRY_COUNT="${WEBAPP_DEPLOY_RETRY_COUNT:-10}"
WEBAPP_DEPLOY_RETRY_SLEEP="${WEBAPP_DEPLOY_RETRY_SLEEP:-30}"
WEBAPP_DEPLOYED=0
for ATTEMPT in $(seq 1 "$WEBAPP_DEPLOY_RETRY_COUNT"); do
	if az webapp deploy \
		--resource-group $RESOURCE_GROUP_NAME \
		--name $WEB_APP_NAME \
		--src-path ${ZIPFILE} \
		--type zip \
		--async true \
		--track-status false; then
		WEBAPP_DEPLOYED=1
		break
	fi
	if [ "$ATTEMPT" -lt "$WEBAPP_DEPLOY_RETRY_COUNT" ]; then
		echo "Attempt $ATTEMPT of $WEBAPP_DEPLOY_RETRY_COUNT to deploy web app [$WEB_APP_NAME] failed. Waiting [$WEBAPP_DEPLOY_RETRY_SLEEP] seconds before retry..."
		sleep "$WEBAPP_DEPLOY_RETRY_SLEEP"
	fi
done

if [ $WEBAPP_DEPLOYED -eq 1 ]; then
	echo "[$ZIPFILE] zip package successfully deployed to the [$WEB_APP_NAME] web app"
else
	echo "Failed to deploy [$ZIPFILE] zip package to the [$WEB_APP_NAME] web app"
	exit 1
fi

# Remove the zip package of the web app
if [ -f "$ZIPFILE" ]; then
	rm "$ZIPFILE"
fi
