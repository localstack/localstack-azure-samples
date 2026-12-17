#!/bin/bash

# Variables
PREFIX="${PREFIX:-local}"
SUFFIX="${SUFFIX:-test}"
RESOURCE_GROUP_NAME="${PREFIX}-rg"
FUNCTION_APP_NAME="${PREFIX}-functionapp-${SUFFIX}"
SCHEDULER_NAME="${PREFIX}-scheduler-${SUFFIX}"
TASK_HUB_NAME="orders"

# Check resource group
az group show \
	--name $RESOURCE_GROUP_NAME \
	--output table

# List resources
az resource list \
	--resource-group $RESOURCE_GROUP_NAME \
	--output table

# Check function app status
az functionapp show \
	--name $FUNCTION_APP_NAME \
	--resource-group $RESOURCE_GROUP_NAME \
	--output table

# Check the scheduler and its endpoint
az durabletask scheduler show \
	--name $SCHEDULER_NAME \
	--resource-group $RESOURCE_GROUP_NAME \
	--query '{Name:name,Location:location,Sku:properties.sku.name,Endpoint:properties.endpoint,State:properties.provisioningState}' \
	--output table \
	--only-show-errors

# Check the task hub and its dashboard
az durabletask taskhub show \
	--name $TASK_HUB_NAME \
	--scheduler-name $SCHEDULER_NAME \
	--resource-group $RESOURCE_GROUP_NAME \
	--query '{Name:name,Dashboard:properties.dashboardUrl,State:properties.provisioningState}' \
	--output table \
	--only-show-errors

# Check the role assignments on the scheduler
az role assignment list \
	--scope "$(az durabletask scheduler show --name $SCHEDULER_NAME --resource-group $RESOURCE_GROUP_NAME --query id --output tsv --only-show-errors)" \
	--query '[].{Role:roleDefinitionName,PrincipalType:principalType}' \
	--output table \
	--only-show-errors
