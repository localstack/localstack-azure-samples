# Bicep Deployment

This directory contains the Bicep template and a deployment script for provisioning the sample in LocalStack for Azure or in Azure. Refer to the [Azure Web App with Azure CosmosDB for NoSQL API](../README.md) guide for details about the sample application.

## Prerequisites

Before deploying this solution, ensure you have the following tools installed:

- [LocalStack for Azure](https://docs.localstack.cloud/azure/): Local Azure cloud emulator for development and testing
- [Visual Studio Code](https://code.visualstudio.com/): Code editor installed on one of the [supported platforms](https://code.visualstudio.com/docs/supporting/requirements#_platforms)
- [Bicep extension](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/install#visual-studio-code-and-bicep-extension): VS Code extension for Bicep language support and IntelliSense
- [Docker](https://docs.docker.com/get-docker/): Container runtime required for LocalStack
- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli): Azure command-line interface, which installs the [Bicep CLI](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/install) on first use
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/): LocalStack command-line interface (proxies the Azure CLI via `lstk az`)
- [.NET SDK 10.0](https://dotnet.microsoft.com/en-us/download/dotnet/10.0): .NET software development kit
- [jq](https://jqlang.org/): JSON processor for scripting and parsing command outputs
- [OpenSSL](https://www.openssl.org/) and [curl](https://curl.se/): sign and send the requests with which the deployment seeds the container with sample activities

### Installing lstk CLI

Deploying to LocalStack requires the `lstk` CLI, which routes Azure CLI commands to the emulator (run `lstk az start-interception` before deploying). Install it using Homebrew:

```bash
brew install localstack/tap/lstk
```

or npm:

```bash
npm install -g @localstack/lstk
```

Alternatively, download a pre-built binary from the [lstk releases page](https://github.com/localstack/lstk/releases). For more information, see the [lstk CLI documentation](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/) and the [lstk GitHub repository](https://github.com/localstack/lstk).

## Architecture Overview

The [deploy.sh](deploy.sh) script creates the [resource group](https://learn.microsoft.com/en-us/azure/azure-resource-manager/management/manage-resource-groups-cli), while [main.bicep](main.bicep) creates the following resources, each through a module in the [modules](modules) folder:

1. [Azure Cosmos DB for NoSQL account](https://learn.microsoft.com/en-us/azure/cosmos-db/overview) ([cosmos-db.bicep](modules/cosmos-db.bicep)): the account, the `vacationplanner` database, and the `activities` container, partitioned by `/username`, with 400 request units per second.
2. [Managed identity](https://learn.microsoft.com/en-us/entra/identity/managed-identities-azure-resources/overview) ([managed-identity.bicep](modules/managed-identity.bicep)): with `MANAGED_IDENTITY_TYPE=UserAssigned`, the default, a user-assigned identity assigned to the web app. With `MANAGED_IDENTITY_TYPE=SystemAssigned`, the web app's own identity instead, which the web app module enables.
3. [Cosmos DB SQL role assignment](https://learn.microsoft.com/en-us/azure/templates/microsoft.documentdb/databaseaccounts/sqlroleassignments) ([cosmos-db-sql-role-assignment.bicep](modules/cosmos-db-sql-role-assignment.bicep)): grants the identity the [Cosmos DB Built-in Data Contributor](https://learn.microsoft.com/en-us/azure/cosmos-db/reference-data-plane-security#built-in-roles) role on the whole account. It's a role of the Cosmos DB account itself, not an Azure RBAC role.
4. [Azure App Service plan](https://learn.microsoft.com/en-us/azure/app-service/overview-hosting-plans) ([app-service-plan.bicep](modules/app-service-plan.bicep)): a B1 Linux plan that hosts the web app.
5. [Azure Web App](https://learn.microsoft.com/en-us/azure/app-service/overview) ([web-app.bicep](modules/web-app.bicep)): hosts the ASP.NET Core Razor Pages *Vacation Planner* application. Its app settings hold the endpoint of the account and the names of the database and the container, and, for a user-assigned identity, its client id in `AZURE_CLIENT_ID`. They hold no key: the app passes `DefaultAzureCredential` to `CosmosClient`, which gets a token for the web app's managed identity.
6. [Log Analytics workspace](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/log-analytics-workspace-overview) ([log-analytics.bicep](modules/log-analytics.bicep)): stores the telemetry of Application Insights, the logs and metrics that the diagnostic settings send to it, and the audit records of the queries run on it.
7. [Application Insights](https://learn.microsoft.com/en-us/azure/azure-monitor/app/app-insights-overview) ([application-insights.bicep](modules/application-insights.bicep)): a workspace-based resource that collects the requests, the calls to Azure Cosmos DB, the log records, the exceptions, the custom events and the custom metric of the web app.
8. [Diagnostic settings](https://learn.microsoft.com/en-us/azure/azure-monitor/data-collection/diagnostic-settings): send the logs and metrics of the web app, the metrics of the App Service plan, the `DataPlaneRequests` and `ControlPlaneRequests` logs and the `Requests` metrics of the Cosmos DB account (in the resource-specific tables `CDBDataPlaneRequests` and `CDBControlPlaneRequests`), and the query audit of the workspace to the Log Analytics workspace.

The resources get the same names as with the [Azure CLI scripts](../scripts/README.md), so the scripts in the [scripts](../scripts) folder validate this deployment and query its telemetry, logs and metrics too.

## Provisioning Scripts

See [deploy.sh](deploy.sh) for the complete deployment script. The script performs the following operations:

- Creates the resource group if it doesn't exist
- Validates the Bicep template, or previews its changes with a what-if operation when `USE_WHAT_IF` is set to `1` in the script
- Deploys the Bicep template, with the managed identity type in `MANAGED_IDENTITY_TYPE`: `UserAssigned` (the default) or `SystemAssigned`
- Extracts the deployment outputs (resource names, URLs) using jq
- Packages the web application code into a zip file and deploys it to the web app, which builds it
- Removes the zip file

## Deployment

You can set up the Azure emulator by utilizing LocalStack for Azure Docker image. Before starting, ensure you have a valid `LOCALSTACK_AUTH_TOKEN` to access the Azure emulator. Refer to the [Auth Token guide](https://docs.localstack.cloud/getting-started/auth-token/) to obtain your Auth Token and specify it in the `LOCALSTACK_AUTH_TOKEN` environment variable. The Azure Docker image is available on the [LocalStack Docker Hub](https://hub.docker.com/r/localstack/localstack-azure). To pull the Azure Docker image, execute the following command:

```bash
docker pull localstack/localstack-azure
```

Start the LocalStack Azure emulator with the lstk CLI:

```bash
# Set the authentication token
export LOCALSTACK_AUTH_TOKEN=<your_auth_token>

# Start the LocalStack Azure emulator
lstk start --type azure

# Route all Azure CLI calls to the LocalStack Azure emulator
lstk az start-interception
```

Navigate to the `bicep` folder:

```bash
cd samples/web-app-cosmosdb-nosql-api/dotnet/bicep
```

Make the script executable:

```bash
chmod +x deploy.sh
```

Run the deployment script, which gives the web app a user-assigned managed identity:

```bash
./deploy.sh
```

To use the web app's system-assigned managed identity instead, set `MANAGED_IDENTITY_TYPE`:

```bash
MANAGED_IDENTITY_TYPE=SystemAssigned ./deploy.sh
```

The same script deploys the sample to Azure: run `lstk az stop-interception` to route the Azure CLI back to Azure, sign in with `az login`, and run it again. See [Microsoft Entra ID authentication](../README.md#microsoft-entra-id-authentication).

## Validation

After deployment, run the validation script of the [scripts](../scripts) folder with the same `MANAGED_IDENTITY_TYPE`:

```bash
MANAGED_IDENTITY_TYPE=UserAssigned ../scripts/validate.sh
```

It shows the resource group, the App Service plan, the web app, the Cosmos DB account, the Log Analytics workspace, the Application Insights component and the resources of the group. It then checks that the managed identity has the Cosmos DB Built-in Data Contributor role on the account, adds an activity through the web app, finds it on the page, and deletes it. On Azure, a new role assignment can take a few minutes to take effect, and the script retries meanwhile.

## Telemetry, logs and metrics

Read the telemetry the web app sent to Application Insights and the logs and metrics the diagnostic settings sent to the workspace:

```bash
../scripts/query-telemetry.sh
../scripts/query-logs-and-metrics.sh
```

See [Application Insights](../README.md#application-insights) and [Logs and metrics](../README.md#logs-and-metrics) for what they read.

## Cleanup

To destroy all created resources:

```bash
# Delete resource group and all contained resources
az group delete --name local-rg --yes --no-wait

# Verify deletion
az group list --output table
```

This will remove all Azure resources created by the Bicep template.

## Related Documentation

- [Azure Bicep Documentation](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/)
- [Bicep reference for Cosmos DB SQL role assignments](https://learn.microsoft.com/en-us/azure/templates/microsoft.documentdb/databaseaccounts/sqlroleassignments)
- [Connect to Azure Cosmos DB for NoSQL with role-based access control and Microsoft Entra ID](https://learn.microsoft.com/en-us/azure/cosmos-db/how-to-connect-role-based-access-control)
- [LocalStack for Azure Documentation](https://docs.localstack.cloud/azure/)
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/)
- [lstk GitHub repository](https://github.com/localstack/lstk)
