# Terraform Deployment

This directory contains the Terraform modules and a deployment script for provisioning the sample in LocalStack for Azure or in Azure. Refer to the [Azure Web App with Azure Managed Redis](../README.md) guide for details about the sample application.

The `run-samples.sh` entries of this deployment, `deploy.sh` with `MANAGED_IDENTITY_TYPE` set to `SystemAssigned` and to `UserAssigned`, each followed by `../scripts/validate.sh`, `../scripts/query-telemetry.sh` and `../scripts/query-logs-and-metrics.sh`, have been validated against the LocalStack for Azure emulator; the deployment has not been run against real Azure yet.

## Prerequisites

Before deploying this solution, ensure you have the following tools installed:

- [LocalStack for Azure](https://docs.localstack.cloud/azure/): Local Azure cloud emulator for development and testing
- [Visual Studio Code](https://code.visualstudio.com/): Code editor installed on one of the [supported platforms](https://code.visualstudio.com/docs/supporting/requirements#_platforms)
- [Terraform](https://developer.hashicorp.com/terraform/downloads): Infrastructure as code tool, version 1.0 or above
- [Docker](https://docs.docker.com/get-docker/): Container runtime required for LocalStack
- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli): Azure command-line interface
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/): LocalStack command-line interface (proxies the Azure CLI via `lstk az`)
- [.NET SDK 10.0](https://dotnet.microsoft.com/en-us/download/dotnet/10.0): .NET software development kit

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

[main.tf](main.tf) creates the resource group and calls a module of the [modules](modules) folder for each of the other resources:

1. [Resource group](https://learn.microsoft.com/en-us/azure/azure-resource-manager/management/manage-resource-groups-cli): holds all the resources of the sample.
2. [Azure Managed Redis](https://learn.microsoft.com/en-us/azure/redis/overview) ([managed_redis](modules/managed_redis)): a `Balanced_B0` cluster (`azurerm_managed_redis`) and its default database, which clients reach over TLS, with the `EnterpriseCluster` clustering policy, the `NoEviction` eviction policy and access keys authentication disabled.
3. [Managed identity](https://learn.microsoft.com/en-us/entra/identity/managed-identities-azure-resources/overview) ([managed_identity](modules/managed_identity)): with `MANAGED_IDENTITY_TYPE=UserAssigned`, the default, a user-assigned identity assigned to the web app. With `MANAGED_IDENTITY_TYPE=SystemAssigned`, the web app's own identity instead, which the web app module enables.
4. [Access policy assignment](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/managed_redis_access_policy_assignment) ([managed_redis_access_policy_assignment](modules/managed_redis_access_policy_assignment)): assigns the database's built-in `default` access policy, which grants every command on every key, to the identity's object id, with an `azurerm_managed_redis_access_policy_assignment` resource. It's an assignment of the database itself, not an Azure RBAC role assignment. The resource takes no name in azurerm 5.1.0: the provider names the assignment after the object id with its dashes, where the Azure CLI scripts and Bicep name it after the object id without them.
5. [Azure App Service plan](https://learn.microsoft.com/en-us/azure/app-service/overview-hosting-plans) ([app_service_plan](modules/app_service_plan)): a B1 Linux plan that hosts the web app.
6. [Azure Web App](https://learn.microsoft.com/en-us/azure/app-service/overview) ([web_app](modules/web_app)): hosts the ASP.NET Core Razor Pages *Vacation Planner* application. Its app settings hold the host name of the cluster and the port of the database (`AZURE_REDIS_HOST`, `AZURE_REDIS_PORT`), and, for a user-assigned identity, its client id in `AZURE_CLIENT_ID`. They hold no key: the app authenticates with a token that `DefaultAzureCredential` gets for the web app's managed identity.
7. [Log Analytics workspace](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/log-analytics-workspace-overview) ([log_analytics](modules/log_analytics)): stores the telemetry of Application Insights, the logs and metrics that the diagnostic settings send to it, and the audit records of the queries run on it.
8. [Application Insights](https://learn.microsoft.com/en-us/azure/azure-monitor/app/app-insights-overview) ([application_insights](modules/application_insights)): a workspace-based resource that collects the requests, the calls to Azure Managed Redis, the log records, the exceptions, the custom events and the custom metric of the web app.
9. [Diagnostic settings](https://learn.microsoft.com/en-us/azure/azure-monitor/data-collection/diagnostic-settings): send the logs and metrics of the web app, the metrics of the App Service plan, the metrics of the Azure Managed Redis cluster, the `ConnectionEvents` logs of its database (in the resource-specific table `REDConnectionEvents`), and the query audit of the workspace to the Log Analytics workspace.

The resources get the same names as with the [Azure CLI scripts](../scripts/README.md), so the scripts in the [scripts](../scripts) folder validate this deployment and query its telemetry, logs and metrics too.

## Provisioning Scripts

You can use the [deploy.sh](deploy.sh) script to deploy all Azure resources and the sample application in a single step. It runs `terraform init`, `terraform plan` and `terraform apply`, with the managed identity type in `MANAGED_IDENTITY_TYPE`: `UserAssigned` (the default) or `SystemAssigned`. It then packages the web application code into a zip file and deploys it to the web app, which builds it.

## Configuration

`providers.tf` hardcodes no endpoint and no subscription. `deploy.sh` exports the variables the [Azure Provider for Terraform](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs) reads natively, so the same files run unmodified against the LocalStack emulator and against Azure:

| Variable                               | Exported when                         | Value                                                     |
| -------------------------------------- | ------------------------------------- | --------------------------------------------------------- |
| `ARM_SUBSCRIPTION_ID`, `ARM_TENANT_ID` | always                                | `az account show`                                         |
| `ARM_METADATA_HOSTNAME`                | the active `az cloud` is `LocalStack` | host of `az cloud show --query endpoints.resourceManager` |

The provider discovers every endpoint of the emulator from `ARM_METADATA_HOSTNAME`, and authenticates with the Azure CLI session on both targets. Against Azure, `deploy.sh` unsets `ARM_METADATA_HOSTNAME`, so the provider uses the endpoints of the public cloud. Running `terraform` directly, rather than through `deploy.sh`, needs these variables exported.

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

Navigate to the `terraform` folder:

```bash
cd samples/web-app-managed-redis/dotnet/terraform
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

This will remove all Azure resources created by the Terraform configuration.

## Related Documentation

- [Terraform Azure Provider Documentation](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs)
- [azurerm_managed_redis](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/managed_redis)
- [azurerm_managed_redis_access_policy_assignment](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/managed_redis_access_policy_assignment)
- [Use Microsoft Entra ID for cache authentication with Azure Managed Redis](https://learn.microsoft.com/en-us/azure/redis/entra-for-authentication)
- [LocalStack for Azure Documentation](https://docs.localstack.cloud/azure/)
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/)
- [lstk GitHub repository](https://github.com/localstack/lstk)
