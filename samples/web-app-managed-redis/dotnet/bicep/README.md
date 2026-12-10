# Bicep Deployment

This directory contains the Bicep template and a deployment script for provisioning the sample in LocalStack for Azure or in Azure. Refer to the [Azure Web App with Azure Managed Redis](../README.md) guide for details about the sample application.

The `run-samples.sh` entries of this deployment, `deploy.sh` with `MANAGED_IDENTITY_TYPE` set to `SystemAssigned` and to `UserAssigned`, each followed by `../scripts/validate.sh`, `../scripts/query-telemetry.sh` and `../scripts/query-logs-and-metrics.sh`, have been validated against the LocalStack for Azure emulator; the deployment has not been run against real Azure yet.

## Prerequisites

Before deploying this solution, ensure you have the following tools installed:

- [LocalStack for Azure](https://docs.localstack.cloud/azure/): Local Azure cloud emulator for development and testing
- [Visual Studio Code](https://code.visualstudio.com/): Code editor installed on one of the [supported platforms](https://code.visualstudio.com/docs/supporting/requirements#_platforms)
- [Bicep extension](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/install#visual-studio-code-and-bicep-extension): VS Code extension for Bicep language support and IntelliSense
- [Docker](https://docs.docker.com/get-docker/): Container runtime required for LocalStack
- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli): Azure command-line interface, which installs the [Bicep CLI](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/install) on first use
- [Bicep CLI](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/install) 0.49.2 or later (`az bicep upgrade`): the modules use the `2026-09-01` API version of `Microsoft.Cache/redisEnterprise`, which earlier versions have no type definitions for, so they warn with BCP081 and leave the properties of these resources unchecked
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/): LocalStack command-line interface (proxies the Azure CLI via `lstk az`)
- [.NET SDK 10.0](https://dotnet.microsoft.com/en-us/download/dotnet/10.0): .NET software development kit
- [jq](https://jqlang.org/): JSON processor for scripting and parsing command outputs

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

1. [Azure Managed Redis](https://learn.microsoft.com/en-us/azure/redis/overview) ([managed-redis.bicep](modules/managed-redis.bicep)): a `Balanced_B0` cluster that requires TLS 1.2, and its `default` database, which clients reach over TLS, with the `EnterpriseCluster` clustering policy, the `NoEviction` eviction policy and access keys authentication disabled.
2. [Managed identity](https://learn.microsoft.com/en-us/entra/identity/managed-identities-azure-resources/overview) ([managed-identity.bicep](modules/managed-identity.bicep)): with `MANAGED_IDENTITY_TYPE=UserAssigned`, the default, a user-assigned identity assigned to the web app. With `MANAGED_IDENTITY_TYPE=SystemAssigned`, the web app's own identity instead, which the web app module enables.
3. [Access policy assignment](https://learn.microsoft.com/en-us/azure/templates/microsoft.cache/redisenterprise/databases/accesspolicyassignments) ([managed-redis-access-policy-assignment.bicep](modules/managed-redis-access-policy-assignment.bicep)): assigns the database's built-in `default` access policy, which grants every command on every key, to the identity's object id. It's an assignment of the database itself, not an Azure RBAC role assignment.
4. [Azure App Service plan](https://learn.microsoft.com/en-us/azure/app-service/overview-hosting-plans) ([app-service-plan.bicep](modules/app-service-plan.bicep)): a B1 Linux plan that hosts the web app.
5. [Azure Web App](https://learn.microsoft.com/en-us/azure/app-service/overview) ([web-app.bicep](modules/web-app.bicep)): hosts the ASP.NET Core Razor Pages *Vacation Planner* application. Its app settings hold the host name of the cluster and the port of the database (`AZURE_REDIS_HOST`, `AZURE_REDIS_PORT`), and, for a user-assigned identity, its client id in `AZURE_CLIENT_ID`. They hold no key: the app authenticates with a token that `DefaultAzureCredential` gets for the web app's managed identity.
6. [Log Analytics workspace](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/log-analytics-workspace-overview) ([log-analytics.bicep](modules/log-analytics.bicep)): stores the telemetry of Application Insights, the logs and metrics that the diagnostic settings send to it, and the audit records of the queries run on it.
7. [Application Insights](https://learn.microsoft.com/en-us/azure/azure-monitor/app/app-insights-overview) ([application-insights.bicep](modules/application-insights.bicep)): a workspace-based resource that collects the requests, the calls to Azure Managed Redis, the log records, the exceptions, the custom events and the custom metric of the web app.
8. [Diagnostic settings](https://learn.microsoft.com/en-us/azure/azure-monitor/data-collection/diagnostic-settings): send the logs and metrics of the web app, the metrics of the App Service plan, the metrics of the Azure Managed Redis cluster, the `ConnectionEvents` logs of its database (in the resource-specific table `REDConnectionEvents`), and the query audit of the workspace to the Log Analytics workspace.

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
cd samples/web-app-managed-redis/dotnet/bicep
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

It shows the resource group, the App Service plan, the web app, the Azure Managed Redis cluster and its database, the Log Analytics workspace, the Application Insights component and the resources of the group. It then checks that the managed identity has the `default` access policy on the database and that access keys authentication is disabled, adds an activity through the web app, finds it on the page and in the JSON API, and deletes it. On Azure, a new access policy assignment can take a few minutes to take effect, and the script retries meanwhile.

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
- [Bicep reference for Azure Managed Redis clusters](https://learn.microsoft.com/en-us/azure/templates/microsoft.cache/redisenterprise)
- [Bicep reference for access policy assignments](https://learn.microsoft.com/en-us/azure/templates/microsoft.cache/redisenterprise/databases/accesspolicyassignments)
- [Use Microsoft Entra ID for cache authentication with Azure Managed Redis](https://learn.microsoft.com/en-us/azure/redis/entra-for-authentication)
- [LocalStack for Azure Documentation](https://docs.localstack.cloud/azure/)
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/)
- [lstk GitHub repository](https://github.com/localstack/lstk)
