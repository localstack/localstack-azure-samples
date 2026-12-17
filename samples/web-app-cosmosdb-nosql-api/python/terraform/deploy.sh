#!/bin/bash

# Variables
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
LOCATION='westeurope'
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
COSMOSDB_ACCOUNT_NAME=$(terraform output -raw cosmosdb_account_name)
PRINCIPAL_ID=$(terraform output -raw principal_id)
COSMOSDB_ENDPOINT=$(terraform output -raw cosmosdb_endpoint)
COSMOSDB_DATABASE_NAME=$(terraform output -raw cosmosdb_database_name)
COSMOSDB_CONTAINER_NAME=$(terraform output -raw cosmosdb_container_name)

# Check if output values are empty
if [[ -z "$WEB_APP_NAME" || -z "$COSMOSDB_ACCOUNT_NAME" ]]; then
	echo "Web App Name or Cosmos DB Account Name is empty. Exiting."
	exit 1
fi

echo "Deployment details:"
echo "- resourceGroupName: $RESOURCE_GROUP_NAME"
echo "- webAppName: $WEB_APP_NAME"
echo "- cosmosDbAccountName: $COSMOSDB_ACCOUNT_NAME"
echo "- principalId of the [$MANAGED_IDENTITY_TYPE] managed identity: $PRINCIPAL_ID"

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

# Change current directory to source folder
cd "../src" || exit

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
