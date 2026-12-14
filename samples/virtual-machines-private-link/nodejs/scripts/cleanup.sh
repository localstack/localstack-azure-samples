#!/bin/bash
set -euo pipefail

# Deletes everything the sample created, whichever way it was deployed: the resource group holds every resource, and
# the SSH key pair sits in the sample's keys folder. On Azure the deletion of the Application Gateway and of Azure
# Bastion takes several minutes; NO_WAIT=1 starts it and returns at once.
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
NO_WAIT="${NO_WAIT:-0}"
RESOURCE_GROUP_NAME="${PREFIX}-rg"
CURRENT_DIR="$(cd "$(dirname "$0")" && pwd)"
SSH_KEY_FILE="$CURRENT_DIR/../keys/${PREFIX}-${SUFFIX}-id_ed25519"

if [[ "$(az group exists --name "$RESOURCE_GROUP_NAME" --only-show-errors | tr -d '\r')" == "true" ]]; then
	if [[ "$NO_WAIT" == "1" ]]; then
		echo "Starting the deletion of the [$RESOURCE_GROUP_NAME] resource group..."
		az group delete --name "$RESOURCE_GROUP_NAME" --yes --no-wait --only-show-errors
		echo "The deletion of the [$RESOURCE_GROUP_NAME] resource group has started"
	else
		echo "Deleting the [$RESOURCE_GROUP_NAME] resource group..."
		az group delete --name "$RESOURCE_GROUP_NAME" --yes --only-show-errors
		if [[ "$(az group exists --name "$RESOURCE_GROUP_NAME" --only-show-errors | tr -d '\r')" == "true" ]]; then
			echo "The [$RESOURCE_GROUP_NAME] resource group still exists"
			exit 1
		fi
		echo "[$RESOURCE_GROUP_NAME] resource group successfully deleted"
	fi
else
	echo "The [$RESOURCE_GROUP_NAME] resource group does not exist"
fi

rm -f "$SSH_KEY_FILE" "$SSH_KEY_FILE.pub"
echo "Removed the SSH key pair [$SSH_KEY_FILE]"
