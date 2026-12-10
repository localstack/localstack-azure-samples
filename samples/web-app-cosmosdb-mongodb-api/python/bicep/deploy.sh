#!/bin/bash

# Variables
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
TEMPLATE="main.bicep"
PARAMETERS="main.bicepparam"
RESOURCE_GROUP_NAME="${PREFIX}-rg"
LOCATION="westeurope"
VALIDATE_TEMPLATE=1
USE_WHAT_IF=0
SUBSCRIPTION_NAME=$(az account show --query name --output tsv)
CURRENT_DIR="$(cd "$(dirname "$0")" && pwd)"
ZIPFILE="planner_website.zip"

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
		--only-show-errors 1> /dev/null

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
echo "Deploying Bicep template [$TEMPLATE]..."
if DEPLOYMENT_OUTPUTS=$(az deployment group create \
	--resource-group $RESOURCE_GROUP_NAME \
	--only-show-errors \
	--template-file $TEMPLATE \
	--parameters $PARAMETERS \
	--parameters location=$LOCATION \
	prefix=$PREFIX \
	suffix=$SUFFIX \
	--query 'properties.outputs' -o json); then
	# Extract only the JSON portion (everything from first { to the end)
	DEPLOYMENT_JSON=$(echo "$DEPLOYMENT_OUTPUTS" | sed -n '/{/,$ p')
	echo "Bicep template [$TEMPLATE] deployed successfully. Outputs:"
	echo "$DEPLOYMENT_JSON" | jq .
	WEB_APP_NAME=$(echo "$DEPLOYMENT_JSON" | jq -r '.webAppName.value')
	ACCOUNT_NAME=$(echo "$DEPLOYMENT_JSON" | jq -r '.accountName.value')
	DATABASE_NAME=$(echo "$DEPLOYMENT_JSON" | jq -r '.databaseName.value')
	COLLECTION_NAME=$(echo "$DEPLOYMENT_JSON" | jq -r '.collectionName.value')
	LOGIN_NAME=$(echo "$DEPLOYMENT_JSON" | jq -r '.username.value')
	DOCUMENT_ENDPOINT=$(echo "$DEPLOYMENT_JSON" | jq -r '.documentEndpoint.value')
	echo "Deployment details:"
	echo "Web App Name: $WEB_APP_NAME"
	echo "Database Account Name: $ACCOUNT_NAME"
	echo "Database Name: $DATABASE_NAME"
	echo "Collection Name: $COLLECTION_NAME"
	echo "Document Endpoint: $DOCUMENT_ENDPOINT"
else
	echo "Failed to deploy Bicep template [$TEMPLATE]"
	exit 1
fi

if [[ -z "$WEB_APP_NAME" || -z "$ACCOUNT_NAME" ]]; then
	echo "Web App Name or Cosmos DB Account Name is empty. Exiting."
	exit 1
fi

if [[ -z "$DATABASE_NAME" || "$DATABASE_NAME" == "null" || -z "$COLLECTION_NAME" || "$COLLECTION_NAME" == "null" || -z "$LOGIN_NAME" || "$LOGIN_NAME" == "null" ]]; then
	echo "The database name, the collection name or the login name is empty. Exiting."
	exit 1
fi

# The connection string of the account, which the script seeds the collection with
echo "Retrieving the connection string of the [$ACCOUNT_NAME] Cosmos DB account to seed the [$COLLECTION_NAME] collection..."
COSMOSDB_CONNECTION_STRING=$(az cosmosdb keys list \
	--name "$ACCOUNT_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--type connection-strings \
	--query "connectionStrings[0].connectionString" \
	--output tsv \
	--only-show-errors | tr -d '\r')

if [[ -z $COSMOSDB_CONNECTION_STRING ]]; then
	echo "Failed to retrieve the connection string of the [$ACCOUNT_NAME] Cosmos DB account"
	exit 1
fi

# Seed the collection with sample activities, as the other samples seed their databases, so that the web app shows some
# on its first start. The activities belong to the user the web app shows, the one its LOGIN_NAME app setting names.
# Every activity has a fixed _id, so a second run finds the ones already there and inserts only the missing ones. On
# Azure the MongoDB endpoint of a new account can take a few minutes to serve the server version the account reports,
# and mongosh refuses the older one meanwhile: the retries cover that time.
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
SEED_RETRY_COUNT=30
SEED_RETRY_SLEEP=10

if ! command -v mongosh &>/dev/null; then
	echo "mongosh, the MongoDB Shell, seeds the [$COLLECTION_NAME] collection with sample activities, but it is not installed: see https://www.mongodb.com/docs/mongodb-shell/install/"
	exit 1
fi

# An id shaped like the ones the web app makes, a hex MD5 hash, here of the user name, the activity name and "_seed"
SAMPLE_DOCUMENTS='[]'
for SAMPLE_ACTIVITY in "${SAMPLE_ACTIVITIES[@]}"; do
	SAMPLE_ID=$(printf '%s' "${LOGIN_NAME}_${SAMPLE_ACTIVITY%%|*}_seed" | openssl dgst -md5 -r | cut -c1-32)
	SAMPLE_DOCUMENTS=$(jq -c --arg id "$SAMPLE_ID" --arg activity "${SAMPLE_ACTIVITY#*|}" \
		'. + [{_id: $id, activity: $activity}]' <<<"$SAMPLE_DOCUMENTS")
done

echo "Seeding the [$COLLECTION_NAME] collection of the [$DATABASE_NAME] database with sample activities..."
for SEED_ATTEMPT in $(seq 1 "$SEED_RETRY_COUNT"); do
	# mongosh reads the names and the activities from the environment, and exits with an error when a write fails. The
	# filter holds the shard key, username, which an upsert into a sharded collection needs.
	if SAMPLE_DOCUMENTS="$SAMPLE_DOCUMENTS" \
		SAMPLE_USERNAME="$LOGIN_NAME" \
		SEED_DATABASE_NAME="$DATABASE_NAME" \
		SEED_COLLECTION_NAME="$COLLECTION_NAME" \
		mongosh "$COSMOSDB_CONNECTION_STRING" --quiet --eval '
			const collection = db.getSiblingDB(process.env.SEED_DATABASE_NAME).getCollection(process.env.SEED_COLLECTION_NAME);
			for (const document of JSON.parse(process.env.SAMPLE_DOCUMENTS)) {
				const result = collection.updateOne(
					{ _id: document._id, username: process.env.SAMPLE_USERNAME },
					{ $setOnInsert: { activity: document.activity, timestamp: new Date().toISOString().slice(0, 19) } },
					{ upsert: true });
				print(result.upsertedCount === 1
					? `Sample activity [${document._id}] inserted into the [${process.env.SEED_COLLECTION_NAME}] collection.`
					: `Sample activity [${document._id}] already exists in the [${process.env.SEED_COLLECTION_NAME}] collection.`);
			}'; then
		break
	fi

	if [[ $SEED_ATTEMPT -lt $SEED_RETRY_COUNT ]]; then
		echo "Attempt $SEED_ATTEMPT of $SEED_RETRY_COUNT to seed the [$COLLECTION_NAME] collection failed; retrying in $SEED_RETRY_SLEEP seconds..."
		sleep "$SEED_RETRY_SLEEP"
	else
		echo "Failed to seed the [$COLLECTION_NAME] collection of the [$DATABASE_NAME] database with sample activities"
		exit 1
	fi
done

# Print the names of the application settings of the web app, never their values, which hold secrets
echo "Retrieving the names of the application settings of the web app [$WEB_APP_NAME]..."
az webapp config appsettings list \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--name "$WEB_APP_NAME" \
	--query "[].name" \
	--output tsv

# Change current directory to source folder
cd "../src" || exit

# Remove any existing zip package of the web app
if [ -f "$ZIPFILE" ]; then
	rm "$ZIPFILE"
fi

# Create the zip package of the web app
echo "Creating zip package of the web app..."
zip -r "$ZIPFILE" app.py mongodb.py gunicorn.conf.py static templates requirements.txt

# Deploy the web app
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

# Print the list of resources in the resource group
echo "Listing resources in resource group [$RESOURCE_GROUP_NAME]..."
az resource list --resource-group "$RESOURCE_GROUP_NAME" --output table 