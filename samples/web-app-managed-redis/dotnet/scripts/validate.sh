#!/bin/bash

# Variables
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
RESOURCE_GROUP_NAME="${PREFIX}-rg"
WEB_APP_NAME="${PREFIX}-webapp-redis-${SUFFIX}"
APP_SERVICE_PLAN_NAME="${WEB_APP_NAME}"
REDIS_CLUSTER_NAME="${WEB_APP_NAME}"
LOG_ANALYTICS_NAME="${PREFIX}-log-analytics-${SUFFIX}"
APPLICATION_INSIGHTS_NAME="${PREFIX}-insights-${SUFFIX}"
# The authentication deploy.sh set up: the access key (None), or a managed identity (SystemAssigned, UserAssigned)
MANAGED_IDENTITY_TYPE="${MANAGED_IDENTITY_TYPE:-None}"
MANAGED_IDENTITY_NAME="${PREFIX}-webapp-redis-identity-${SUFFIX}"
REDIS_ACCESS_POLICY_NAME='default'
# The round trip through the web app waits for the app to start and, on Azure, for a new access policy assignment to
# reach the database
ROUND_TRIP_RETRY_COUNT="${ROUND_TRIP_RETRY_COUNT:-60}"
ROUND_TRIP_RETRY_SLEEP="${ROUND_TRIP_RETRY_SLEEP:-10}"

case "$MANAGED_IDENTITY_TYPE" in
None | SystemAssigned | UserAssigned) ;;
*)
	echo "MANAGED_IDENTITY_TYPE must be None, SystemAssigned or UserAssigned, not [$MANAGED_IDENTITY_TYPE]."
	exit 1
	;;
esac

# On Windows, Git Bash and MSYS2 shells pass a path such as /tmp/... unconverted to Windows programs
# (az, curl, jq, python, docker) when MSYS_NO_PATHCONV=1 is set, as the README asks. cygpath, which
# those shells provide, returns the C:/... form those programs can open; elsewhere the path is unchanged.
native_path() {
	if command -v cygpath >/dev/null 2>&1; then
		cygpath -m "$1"
	else
		echo "$1"
	fi
}

# Where curl discards a response body. Git Bash and MSYS2 shells hand a Windows curl /dev/null
# unchanged when MSYS_NO_PATHCONV=1 is set, as the README asks, and it cannot open that path, so it
# gets the NUL device instead; MSYS2's own curl, under /usr/bin, opens /dev/null as on Linux and macOS.
null_device() {
	if command -v cygpath >/dev/null 2>&1 && [[ "$(command -v curl)" != /usr/bin/* ]]; then
		echo NUL
	else
		echo /dev/null
	fi
}

# Add an activity through the web app, find it on the page that lists the activities and in the JSON API, and delete
# it. The app reads and writes the Azure Managed Redis database with the access key or as its managed identity, so the
# round trip proves the credential: with a managed identity, the identity's access policy assignment.
check_round_trip() {
	local host_name url cookies_file cookies discard activity page token status activity_id attempt listed
	local token_args=()

	host_name=$(az webapp show \
		--name "$WEB_APP_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query defaultHostName \
		--output tsv \
		--only-show-errors | tr -d '\r')

	if [[ -z $host_name ]]; then
		echo "Error: no default host name found for the [$WEB_APP_NAME] web app"
		exit 1
	fi

	url="https://$host_name"
	cookies_file=$(mktemp "${TMPDIR:-/tmp}/managed_redis_cookies.XXXXXX")
	cookies=$(native_path "$cookies_file")
	discard=$(null_device)
	activity="validation-$(date +%s)"
	echo -e "\nAdding the [$activity] activity through the [$WEB_APP_NAME] web app at [$url]..."

	for attempt in $(seq 1 "$ROUND_TRIP_RETRY_COUNT"); do
		page=$(curl --max-time 30 -s -c "$cookies" -b "$cookies" "$url/")

		if [[ $page == *'name="activity"'* ]]; then
			# The .NET app's forms carry an antiforgery token, which a post must send back with the cookie it came with
			token=$(printf '%s' "$page" | grep -o '<input[^>]*__RequestVerificationToken[^>]*>' | head -n 1 | sed -n 's/.*value="\([^"]*\)".*/\1/p')
			token_args=()
			if [[ -n $token ]]; then
				token_args=(--data-urlencode "__RequestVerificationToken=$token")
			fi

			status=$(curl --max-time 30 -s -o "$discard" -w '%{http_code}' -c "$cookies" -b "$cookies" \
				--data-urlencode "activity=$activity" \
				--data-urlencode "row_id=" \
				"${token_args[@]}" \
				"$url/")
			page=$(curl --max-time 30 -s -c "$cookies" -b "$cookies" "$url/")
			activity_id=$(printf '%s' "$page" | grep -o "data-id=\"[^\"]*\" data-activity=\"$activity\"" | head -n 1 | sed 's/^data-id="\([^"]*\)".*/\1/')

			if [[ -n $activity_id ]]; then
				echo "The [$WEB_APP_NAME] web app stored the [$activity] activity as field [$activity_id] of its Redis hash and read it back"
				break
			fi
			echo "Attempt $attempt of $ROUND_TRIP_RETRY_COUNT: the web app answered [$status] to the new activity, which its page doesn't list yet."
		else
			echo "Attempt $attempt of $ROUND_TRIP_RETRY_COUNT: the web app doesn't serve its page yet."
		fi

		if [ "$attempt" -lt "$ROUND_TRIP_RETRY_COUNT" ]; then
			sleep "$ROUND_TRIP_RETRY_SLEEP"
		fi
	done

	if [[ -z $activity_id ]]; then
		rm -f "$cookies_file"
		echo "Error: the [$WEB_APP_NAME] web app didn't store and list the [$activity] activity after $ROUND_TRIP_RETRY_COUNT attempts"
		exit 1
	fi

	# The JSON API of the web app reads the activities from the database too
	listed=$(curl --max-time 30 -s "$url/api/activities" | jq -r --arg id "$activity_id" '[.[] | select(.id == $id)] | first | .activity // empty')
	if [[ $listed == "$activity" ]]; then
		echo "The JSON API of the [$WEB_APP_NAME] web app lists the [$activity] activity"
	else
		rm -f "$cookies_file"
		echo "Error: the JSON API of the [$WEB_APP_NAME] web app at [$url/api/activities] doesn't list the [$activity] activity"
		exit 1
	fi

	# Delete the activity, with the antiforgery token of the page that lists it
	token=$(printf '%s' "$page" | grep -o '<input[^>]*__RequestVerificationToken[^>]*>' | head -n 1 | sed -n 's/.*value="\([^"]*\)".*/\1/p')
	token_args=()
	if [[ -n $token ]]; then
		token_args=(--data-urlencode "__RequestVerificationToken=$token")
	fi

	status=$(curl --max-time 30 -s -o "$discard" -w '%{http_code}' -c "$cookies" -b "$cookies" -X POST \
		"${token_args[@]}" \
		"$url/delete/$activity_id")
	page=$(curl --max-time 30 -s -c "$cookies" -b "$cookies" "$url/")
	rm -f "$cookies_file"

	# The app confirms the deletion on the next page, which must also have read the activities again: after a failed
	# read it renders the form with no activities, which would hide an activity it did not delete
	if [[ $page == *'Activity deleted.'* && $page != *'Failed to load the activities.'* &&
		$page == *'name="activity"'* && $page != *"data-id=\"$activity_id\""* ]]; then
		echo "The [$WEB_APP_NAME] web app deleted the [$activity] activity"
	else
		echo "Error: the [$WEB_APP_NAME] web app answered [$status] to the deletion of the [$activity] activity, without confirming it or with the activity still listed"
		exit 1
	fi
}

# The az redisenterprise commands come with the redisenterprise extension of the Azure CLI, which the Bicep and
# Terraform deployments don't install
if ! az extension show --name redisenterprise --only-show-errors &>/dev/null; then
	echo "Installing the [redisenterprise] extension of the Azure CLI..."
	if ! az extension add --name redisenterprise --only-show-errors 1>/dev/null; then
		echo "Failed to install the [redisenterprise] extension of the Azure CLI"
		exit 1
	fi
fi

# Check resource group
echo -e "[$RESOURCE_GROUP_NAME] resource group:\n"
az group show \
	--name "$RESOURCE_GROUP_NAME" \
	--output table \
	--only-show-errors

# Check App Service Plan
echo -e "\n[$APP_SERVICE_PLAN_NAME] app service plan:\n"
az appservice plan show \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--name "$APP_SERVICE_PLAN_NAME" \
	--output table \
	--only-show-errors

# Check Azure Web App
echo -e "\n[$WEB_APP_NAME] web app:\n"
az webapp show \
	--name "$WEB_APP_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query '{Name:name,State:state,Location:location,DefaultHostName:defaultHostName}' \
	--output table \
	--only-show-errors

# Check Azure Managed Redis cluster
echo -e "\n[$REDIS_CLUSTER_NAME] Azure Managed Redis cluster:\n"
az redisenterprise show \
	--name "$REDIS_CLUSTER_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query '{Name:name,Location:location,ResourceGroup:resourceGroup,Sku:sku.name,HostName:hostName,MinimumTlsVersion:minimumTlsVersion,State:provisioningState}' \
	--output table \
	--only-show-errors

if [[ $? != 0 ]]; then
	echo "Error: the [$REDIS_CLUSTER_NAME] Azure Managed Redis cluster doesn't exist in the [$RESOURCE_GROUP_NAME] resource group"
	exit 1
fi

# Check its database
echo -e "\n[$REDIS_CLUSTER_NAME] Azure Managed Redis database:\n"
az redisenterprise database show \
	--cluster-name "$REDIS_CLUSTER_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query '{Name:name,Port:port,ClientProtocol:clientProtocol,ClusteringPolicy:clusteringPolicy,EvictionPolicy:evictionPolicy,AccessKeysAuthentication:accessKeysAuthentication,State:resourceState}' \
	--output table \
	--only-show-errors

# Check Log Analytics workspace
echo -e "\n[$LOG_ANALYTICS_NAME] Log Analytics workspace:\n"
az monitor log-analytics workspace show \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--workspace-name "$LOG_ANALYTICS_NAME" \
	--query '{Name:name,Location:location,ResourceGroup:resourceGroup,Sku:sku.name,RetentionInDays:retentionInDays}' \
	--output table \
	--only-show-errors

# Check Application Insights component
echo -e "\n[$APPLICATION_INSIGHTS_NAME] Application Insights component:\n"
az monitor app-insights component show \
	--app "$APPLICATION_INSIGHTS_NAME" \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--query '{Name:name,Location:location,ResourceGroup:resourceGroup,ApplicationType:applicationType,WorkspaceResourceId:workspaceResourceId}' \
	--output table \
	--only-show-errors

# List resources
echo -e "\n[$RESOURCE_GROUP_NAME] all resources:\n"
az resource list \
	--resource-group "$RESOURCE_GROUP_NAME" \
	--output table \
	--only-show-errors

if [[ $MANAGED_IDENTITY_TYPE != "None" ]]; then
	# The principal the web app authenticates as
	if [[ $MANAGED_IDENTITY_TYPE == "SystemAssigned" ]]; then
		PRINCIPAL_ID=$(az webapp identity show \
			--name "$WEB_APP_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--query principalId \
			--output tsv \
			--only-show-errors | tr -d '\r')
	else
		PRINCIPAL_ID=$(az identity show \
			--name "$MANAGED_IDENTITY_NAME" \
			--resource-group "$RESOURCE_GROUP_NAME" \
			--query principalId \
			--output tsv \
			--only-show-errors | tr -d '\r')
	fi

	# Check the access policy assignments of the database
	echo -e "\n[$REDIS_CLUSTER_NAME] Azure Managed Redis database access policy assignments:\n"
	az redisenterprise database access-policy-assignment list \
		--cluster-name "$REDIS_CLUSTER_NAME" \
		--database-name "default" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query '[].{Name:name,AccessPolicy:accessPolicyName,ObjectId:user.objectId,State:provisioningState}' \
		--output table \
		--only-show-errors

	ASSIGNMENT_COUNT=$(az redisenterprise database access-policy-assignment list \
		--cluster-name "$REDIS_CLUSTER_NAME" \
		--database-name "default" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query "length([?user.objectId=='$PRINCIPAL_ID' && accessPolicyName=='$REDIS_ACCESS_POLICY_NAME'])" \
		--output tsv \
		--only-show-errors | tr -d '\r')

	if [[ -n $PRINCIPAL_ID && $ASSIGNMENT_COUNT -gt 0 ]]; then
		echo -e "\nThe $MANAGED_IDENTITY_TYPE managed identity [$PRINCIPAL_ID] of the web app has the [$REDIS_ACCESS_POLICY_NAME] access policy on the database"
	else
		echo -e "\nError: the $MANAGED_IDENTITY_TYPE managed identity [$PRINCIPAL_ID] of the web app has no [$REDIS_ACCESS_POLICY_NAME] access policy on the database"
		exit 1
	fi

	# With a managed identity, nothing may authenticate with an access key
	ACCESS_KEYS_AUTHENTICATION=$(az redisenterprise database show \
		--cluster-name "$REDIS_CLUSTER_NAME" \
		--resource-group "$RESOURCE_GROUP_NAME" \
		--query accessKeysAuthentication \
		--output tsv \
		--only-show-errors | tr -d '\r')

	if [[ $ACCESS_KEYS_AUTHENTICATION == "Disabled" ]]; then
		echo "Access keys authentication is disabled on the database: the web app can only authenticate with Microsoft Entra ID"
	else
		echo "Error: access keys authentication is [$ACCESS_KEYS_AUTHENTICATION] on the database, not [Disabled]"
		exit 1
	fi
fi

check_round_trip
