#!/bin/bash

# Usage: call-orchestrations.sh [function-app-name]
#
# Drives the order fulfillment of the function app named by the first argument, else by FUNCTION_APP_NAME, else the
# default name the deploy scripts use: restocks two products, submits a small order (fulfilled at once) and a large one
# (approved by an external event), and reads the stock the inventory entities hold. Every orchestration runs on the
# Durable Task Scheduler.

# Variables
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
RESOURCE_GROUP_NAME="${RESOURCE_GROUP_NAME:-${PREFIX}-rg}"
FUNCTION_APP_NAME="${1:-${FUNCTION_APP_NAME:-${PREFIX}-functionapp-${SUFFIX}}}"
POLL_ATTEMPTS="${POLL_ATTEMPTS:-60}"
POLL_SLEEP="${POLL_SLEEP:-5}"
READY_ATTEMPTS="${READY_ATTEMPTS:-60}"
READY_SLEEP="${READY_SLEEP:-10}"
RUN_ID="$(date +%s)"

# Retrieve the host name of the function app
FUNCTION_APP_HOST_NAME=$(az functionapp show \
	--name $FUNCTION_APP_NAME \
	--resource-group $RESOURCE_GROUP_NAME \
	--query defaultHostName \
	--output tsv \
	--only-show-errors 2>/dev/null)

if [[ -n $FUNCTION_APP_HOST_NAME ]]; then
	echo "Successfully retrieved the host name [$FUNCTION_APP_HOST_NAME] of the function app [$FUNCTION_APP_NAME]"
else
	echo "Failed to retrieve the host name of the function app [$FUNCTION_APP_NAME]"
	exit 1
fi
BASE_URL="https://${FUNCTION_APP_HOST_NAME}/api"

# Poll an order until its fulfillment reaches the runtime status, or until its custom status reaches the stage, given
wait_for_order() {
	local instance_id="$1"
	local runtime_status="$2"
	local stage="$3"
	local body

	for ((ATTEMPT = 1; ATTEMPT <= POLL_ATTEMPTS; ATTEMPT++)); do
		body=$(curl --silent --max-time 30 "$BASE_URL/orders/$instance_id")
		if [[ -n $runtime_status && $(echo "$body" | jq -r '.runtimeStatus // empty' 2>/dev/null) == "$runtime_status" ]]; then
			echo "$body"
			return 0
		fi
		if [[ -n $stage && $(echo "$body" | jq -r '.customStatus.stage // empty' 2>/dev/null) == "$stage" ]]; then
			echo "$body"
			return 0
		fi
		sleep $POLL_SLEEP
	done
	echo "Last status of the order [$instance_id]: $body" >&2
	return 1
}

# Submit an order, retrying while the function app starts
submit_order() {
	local order="$1"
	local response

	for ((ATTEMPT = 1; ATTEMPT <= POLL_ATTEMPTS; ATTEMPT++)); do
		response=$(curl --silent --max-time 60 --request POST --header "Content-Type: application/json" --data "$order" "$BASE_URL/orders")
		if [[ -n $(echo "$response" | jq -r '.id // .Id // empty' 2>/dev/null) ]]; then
			echo "$response" | jq -r '.id // .Id'
			return 0
		fi
		sleep $POLL_SLEEP
	done
	echo "Last answer to the order: $response" >&2
	return 1
}

# Wait until the function app reaches the scheduler. On Azure a role assignment made just before, as the Bicep and
# Terraform deployments do, can take a few minutes to reach the scheduler, and until then every call that reads or
# writes an orchestration or an entity answers 500. Reading a product's stock changes nothing, so it is safe to repeat
echo "Waiting for the function app [$FUNCTION_APP_NAME] to reach the scheduler..."
READY=0
for ((ATTEMPT = 1; ATTEMPT <= READY_ATTEMPTS; ATTEMPT++)); do
	STATUS_CODE=$(curl --silent --output /dev/null --write-out "%{http_code}" --max-time 60 "$BASE_URL/inventory/keyboard")

	if [[ $STATUS_CODE == 200 ]]; then
		READY=1
		break
	fi

	echo "Attempt $ATTEMPT of $READY_ATTEMPTS: reading the stock answered HTTP status [$STATUS_CODE]. Waiting [$READY_SLEEP] seconds before retry..."
	sleep $READY_SLEEP
done

if [[ $READY == 1 ]]; then
	echo "The function app [$FUNCTION_APP_NAME] reaches the scheduler"
else
	echo "The function app [$FUNCTION_APP_NAME] did not reach the scheduler"
	exit 1
fi

# Restock the products
for PRODUCT in keyboard monitor; do
	echo "Restocking product [$PRODUCT] with 50 units..."
	STATUS_CODE=$(curl --silent --output /dev/null --write-out "%{http_code}" --max-time 60 \
		--request POST --header "Content-Type: application/json" --data "50" "$BASE_URL/inventory/$PRODUCT")

	if [[ $STATUS_CODE == 202 ]]; then
		echo "Product [$PRODUCT] successfully restocked"
	else
		echo "Failed to restock product [$PRODUCT]: HTTP status [$STATUS_CODE]"
		exit 1
	fi
done

# A small order is fulfilled without approval
echo "Submitting a small order..."
SMALL_ORDER_ID=$(submit_order "{\"orderId\": \"small-$RUN_ID\", \"items\": [{\"product\": \"keyboard\", \"quantity\": 1, \"price\": 40}]}")

if [[ -n $SMALL_ORDER_ID ]]; then
	echo "Small order submitted as instance [$SMALL_ORDER_ID]"
else
	echo "Failed to submit the small order"
	exit 1
fi

RESULT=$(wait_for_order "$SMALL_ORDER_ID" "Completed" "")

if [[ $? == 0 ]]; then
	echo "Small order [$SMALL_ORDER_ID] fulfilled: $(echo "$RESULT" | jq -c '.output')"
else
	echo "The small order [$SMALL_ORDER_ID] was not fulfilled"
	exit 1
fi

# A large order waits for its approval, given by an external event
echo "Submitting a large order..."
LARGE_ORDER_ID=$(submit_order "{\"orderId\": \"large-$RUN_ID\", \"items\": [{\"product\": \"monitor\", \"quantity\": 2, \"price\": 200}, {\"product\": \"keyboard\", \"quantity\": 3, \"price\": 40}]}")

if [[ -n $LARGE_ORDER_ID ]]; then
	echo "Large order submitted as instance [$LARGE_ORDER_ID]"
else
	echo "Failed to submit the large order"
	exit 1
fi

RESULT=$(wait_for_order "$LARGE_ORDER_ID" "" "awaiting-approval")

if [[ $? == 0 ]]; then
	echo "Large order [$LARGE_ORDER_ID] awaits its approval: $(echo "$RESULT" | jq -c '.customStatus')"
else
	echo "The large order [$LARGE_ORDER_ID] never asked for its approval"
	exit 1
fi

echo "Approving the large order [$LARGE_ORDER_ID]..."
STATUS_CODE=$(curl --silent --output /dev/null --write-out "%{http_code}" --max-time 60 \
	--request POST --header "Content-Type: application/json" --data '{"approvedBy": "manager"}' "$BASE_URL/orders/$LARGE_ORDER_ID/approve")

if [[ $STATUS_CODE == 202 ]]; then
	echo "Large order [$LARGE_ORDER_ID] successfully approved"
else
	echo "Failed to approve the large order [$LARGE_ORDER_ID]: HTTP status [$STATUS_CODE]"
	exit 1
fi

RESULT=$(wait_for_order "$LARGE_ORDER_ID" "Completed" "")

if [[ $? == 0 ]]; then
	echo "Large order [$LARGE_ORDER_ID] fulfilled: $(echo "$RESULT" | jq -c '.output')"
else
	echo "The large order [$LARGE_ORDER_ID] was not fulfilled"
	exit 1
fi

# Read the stock the inventory entities hold
for PRODUCT in keyboard monitor; do
	STOCK=$(curl --silent --max-time 30 "$BASE_URL/inventory/$PRODUCT" | jq -r '.stock')

	if [[ -n $STOCK ]]; then
		echo "Product [$PRODUCT] has [$STOCK] units in stock"
	else
		echo "Failed to read the stock of product [$PRODUCT]"
		exit 1
	fi
done
