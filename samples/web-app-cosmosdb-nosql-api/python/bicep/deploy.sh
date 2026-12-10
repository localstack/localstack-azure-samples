#!/bin/bash

# Variables
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
TEMPLATE="main.bicep"
PARAMETERS="main.bicepparam"
RESOURCE_GROUP_NAME="$PREFIX-rg"
LOCATION="westeurope"
VALIDATE_TEMPLATE=1
USE_WHAT_IF=0
SUBSCRIPTION_NAME=$(az account show --query name --output tsv)
CURRENT_DIR="$(cd "$(dirname "$0")" && pwd)"

# The web app reaches the Cosmos DB account with Microsoft Entra ID, as a managed identity granted the Cosmos DB
# Built-in Data Contributor role on the account: no key appears anywhere. UserAssigned (the default) creates a
# user-assigned identity and assigns it to the web app; SystemAssigned enables the web app's own identity.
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

# Validates if the resource group exists in the subscription, if not creates it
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

# Validates the Bicep template
if [[ $VALIDATE_TEMPLATE == 1 ]]; then
	if [[ $USE_WHAT_IF == 1 ]]; then
		# Execute a deployment What-If operation at resource group scope.
		echo "Previewing changes deployed by Bicep template [$TEMPLATE]..."
		az deployment group what-if \
			--resource-group $RESOURCE_GROUP_NAME \
			--template-file $TEMPLATE \
			--parameters $PARAMETERS \
			--parameters location=$LOCATION \
			prefix=$PREFIX \
			suffix=$SUFFIX \
			managedIdentityType=$MANAGED_IDENTITY_TYPE \
			--only-show-errors

		if [[ $? == 0 ]]; then
			echo "Bicep template [$TEMPLATE] validation succeeded"
		else
			echo "Failed to validate Bicep template [$TEMPLATE]"
			exit 1
		fi
	else
		# Validate the Bicep template
		echo "Validating Bicep template [$TEMPLATE]..."
		output=$(az deployment group validate \
			--resource-group $RESOURCE_GROUP_NAME \
			--template-file $TEMPLATE \
			--parameters $PARAMETERS \
			--parameters location=$LOCATION \
			prefix=$PREFIX \
			suffix=$SUFFIX \
			managedIdentityType=$MANAGED_IDENTITY_TYPE \
			--only-show-errors)

		if [[ $? == 0 ]]; then
			echo "Bicep template [$TEMPLATE] validation succeeded"
		else
			echo "Failed to validate Bicep template [$TEMPLATE]"
			echo "$output"
			exit 1
		fi
	fi
fi

# Deploy the Bicep template
echo "Deploying Bicep template [$TEMPLATE] with a [$MANAGED_IDENTITY_TYPE] managed identity..."
if DEPLOYMENT_OUTPUTS=$(az deployment group create \
	--resource-group $RESOURCE_GROUP_NAME \
	--only-show-errors \
	--template-file $TEMPLATE \
	--parameters $PARAMETERS \
	--parameters location=$LOCATION \
	prefix=$PREFIX \
	suffix=$SUFFIX \
	managedIdentityType=$MANAGED_IDENTITY_TYPE \
	--query 'properties.outputs' -o json); then
	echo "Bicep template [$TEMPLATE] deployed successfully. Outputs:"
	echo "$DEPLOYMENT_OUTPUTS" | jq .
	APP_SERVICE_PLAN_NAME=$(echo "$DEPLOYMENT_OUTPUTS" | jq -r '.appServicePlanName.value')
	WEB_APP_NAME=$(echo "$DEPLOYMENT_OUTPUTS" | jq -r '.webAppName.value')
	WEB_APP_URL=$(echo "$DEPLOYMENT_OUTPUTS" | jq -r '.webAppUrl.value')
	COSMOSDB_ACCOUNT_NAME=$(echo "$DEPLOYMENT_OUTPUTS" | jq -r '.cosmosDbAccountName.value')
	COSMOSDB_ENDPOINT=$(echo "$DEPLOYMENT_OUTPUTS" | jq -r '.cosmosDbEndpoint.value')
	COSMOSDB_DATABASE_NAME=$(echo "$DEPLOYMENT_OUTPUTS" | jq -r '.databaseName.value')
	COSMOSDB_CONTAINER_NAME=$(echo "$DEPLOYMENT_OUTPUTS" | jq -r '.containerName.value')
	PRINCIPAL_ID=$(echo "$DEPLOYMENT_OUTPUTS" | jq -r '.principalId.value')
	echo "Deployment details:"
	echo "- appServicePlanName: $APP_SERVICE_PLAN_NAME"
	echo "- webAppName: $WEB_APP_NAME"
	echo "- webAppUrl: $WEB_APP_URL"
	echo "- cosmosDbAccountName: $COSMOSDB_ACCOUNT_NAME"
	echo "- cosmosDbEndpoint: $COSMOSDB_ENDPOINT"
	echo "- principalId of the [$MANAGED_IDENTITY_TYPE] managed identity: $PRINCIPAL_ID"
else
	echo "Failed to deploy Bicep template [$TEMPLATE]"
	exit 1
fi

# Validation before deploying the web app
if [[ -z "$WEB_APP_NAME" || "$WEB_APP_NAME" == "null" ]]; then
	echo "Web App Name is empty. Exiting."
	exit 1
fi

if [[ -z "$COSMOSDB_ENDPOINT" || "$COSMOSDB_ENDPOINT" == "null" || -z "$COSMOSDB_DATABASE_NAME" || "$COSMOSDB_DATABASE_NAME" == "null" || -z "$COSMOSDB_CONTAINER_NAME" || "$COSMOSDB_CONTAINER_NAME" == "null" ]]; then
	echo "The endpoint, the database name or the container name of the Cosmos DB account is empty. Exiting."
	exit 1
fi

# Seed the container with sample activities, as the other samples seed their databases, so that the web app shows some
# on its first start. The Azure CLI has no command that writes an item, so the script calls the REST API of the
# account, signed with its primary key. Every activity has a fixed id, so a second run finds the ones already there
# (409 Conflict) and inserts only the missing ones. The web app shows the activities of the user its LOGIN_NAME app
# setting names; the sample leaves it unset, so the web app shows the activities of alex.
SAMPLE_USERNAME="alex"
SAMPLE_ACTIVITIES=(
	"pisa|Visit the Leaning Tower in Pisa"
	"volterra|Explore Etruscan walls in Volterra"
	"san-gimignano|Climb Torre Grossa in San Gimignano"
	"siena|Walk across Piazza del Campo in Siena"
	"montalcino|Taste Brunello wine in Montalcino"
	"pienza|Sample Pecorino cheese in Pienza"
	"florence|Admire Michelangelo's David in Florence"
	"viareggio-beach|Relax by the beach in Viareggio"
	"viareggio-promenade|Stroll along the Viareggio promenade"
)
SEED_RETRY_COUNT=5
SEED_RETRY_SLEEP=10

echo "Retrieving the primary key of the [$COSMOSDB_ACCOUNT_NAME] Cosmos DB account to seed the [$COSMOSDB_CONTAINER_NAME] container..."
SEED_ACCOUNT_KEY=$(az cosmosdb keys list \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--name "$COSMOSDB_ACCOUNT_NAME" \
	--query "primaryMasterKey" \
	--output tsv \
	--only-show-errors | tr -d '\r')

if [[ -z $SEED_ACCOUNT_KEY ]]; then
	echo "Failed to retrieve the primary key of the [$COSMOSDB_ACCOUNT_NAME] Cosmos DB account"
	exit 1
fi

# The request is signed with an HMAC-SHA256 whose key is the account key decoded from base64, which openssl takes in hex
SEED_KEY_HEX=$(printf '%s' "$SEED_ACCOUNT_KEY" | openssl base64 -d -A | od -An -v -tx1 | tr -d ' \n')
SEED_ENDPOINT=$(printf '%s' "$COSMOSDB_ENDPOINT" | tr -d '\r')
SEED_RESOURCE_LINK="dbs/$COSMOSDB_DATABASE_NAME/colls/$COSMOSDB_CONTAINER_NAME"
SEED_PARTITION_KEY=$(jq -cn --arg username "$SAMPLE_USERNAME" '[$username]')

echo "Seeding the [$COSMOSDB_CONTAINER_NAME] container of the [$COSMOSDB_DATABASE_NAME] database with sample activities..."
for SAMPLE_ACTIVITY in "${SAMPLE_ACTIVITIES[@]}"; do
	# An id shaped like the ones the web app makes, a hex MD5 hash, here of the user name, the activity name and "_seed"
	SAMPLE_ID=$(printf '%s' "${SAMPLE_USERNAME}_${SAMPLE_ACTIVITY%%|*}_seed" | openssl dgst -md5 -r | cut -c1-32)
	SAMPLE_DOCUMENT=$(jq -cn \
		--arg id "$SAMPLE_ID" \
		--arg username "$SAMPLE_USERNAME" \
		--arg activity "${SAMPLE_ACTIVITY#*|}" \
		--arg timestamp "$(date -u +%Y-%m-%dT%H:%M:%S)" \
		'{id: $id, username: $username, activity: $activity, timestamp: $timestamp}')

	for SEED_ATTEMPT in $(seq 1 "$SEED_RETRY_COUNT"); do
		# The signature covers the verb, the resource type, the link of the container and the date, all but the link
		# in lower case, and the token goes URL-encoded in the Authorization header
		SEED_DATE=$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S GMT')
		SEED_SIGNATURE=$(printf 'post\ndocs\n%s\n%s\n\n' "$SEED_RESOURCE_LINK" "$(printf '%s' "$SEED_DATE" | tr '[:upper:]' '[:lower:]')" |
			openssl dgst -sha256 -mac HMAC -macopt "hexkey:$SEED_KEY_HEX" -binary | openssl base64 -A)
		SEED_AUTHORIZATION=$(printf 'type=master&ver=1.0&sig=%s' "$SEED_SIGNATURE" |
			sed -e 's/%/%25/g' -e 's/&/%26/g' -e 's/=/%3D/g' -e 's/+/%2B/g' -e 's#/#%2F#g')
		SEED_RESPONSE=$(curl --silent --show-error \
			--request POST "${SEED_ENDPOINT%/}/$SEED_RESOURCE_LINK/docs" \
			--header "Authorization: $SEED_AUTHORIZATION" \
			--header "x-ms-date: $SEED_DATE" \
			--header "x-ms-version: 2018-12-31" \
			--header "x-ms-documentdb-partitionkey: $SEED_PARTITION_KEY" \
			--header "Content-Type: application/json" \
			--data "$SAMPLE_DOCUMENT" \
			--write-out '\n%{http_code}' 2>&1)
		SEED_STATUS=${SEED_RESPONSE##*$'\n'}

		if [[ $SEED_STATUS == "201" || $SEED_STATUS == "409" ]]; then
			break
		fi

		if [[ $SEED_ATTEMPT -lt $SEED_RETRY_COUNT ]]; then
			echo "Attempt $SEED_ATTEMPT of $SEED_RETRY_COUNT to insert sample activity [$SAMPLE_ID] failed with status [$SEED_STATUS]; retrying in $SEED_RETRY_SLEEP seconds..."
			sleep "$SEED_RETRY_SLEEP"
		fi
	done

	case "$SEED_STATUS" in
	201) echo "Sample activity [$SAMPLE_ID] inserted into the [$COSMOSDB_CONTAINER_NAME] container." ;;
	409) echo "Sample activity [$SAMPLE_ID] already exists in the [$COSMOSDB_CONTAINER_NAME] container." ;;
	*)
		echo "Failed to insert sample activity [$SAMPLE_ID] into the [$COSMOSDB_CONTAINER_NAME] container: status [$SEED_STATUS]"
		echo "${SEED_RESPONSE%$'\n'*}"
		exit 1
		;;
	esac
done

# The zip package is named after the web app, so deployments with different prefixes don't overwrite each other's
ZIPFILE="${WEB_APP_NAME}.zip"

# CD into the web app directory
cd ../src || exit

# Remove any existing zip package of the web app
if [ -f "$ZIPFILE" ]; then
	rm "$ZIPFILE"
fi

# Create the zip package of the web app
echo "Creating zip package of the web app..."
zip -r "$ZIPFILE" app.py cosmosdb_client.py gunicorn.conf.py static templates requirements.txt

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
		echo "Attempt $ATTEMPT of $WEBAPP_DEPLOY_RETRY_COUNT to deploy web app [$WEB_APP_NAME] failed. Waiting [$WEBAPP_DEPLOY_RETRY_SLEEP] seconds before retry..."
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
