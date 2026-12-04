# Azure CLI Deployment

This directory includes Bash scripts designed for deploying and testing the sample Web App utilizing the `lstk` CLI. For further details about the sample application, refer to the [Azure Web App with Azure Managed Redis](../README.md).

The `run-samples.sh` entries of these scripts, `deploy.sh` with the default `MANAGED_IDENTITY_TYPE` (`None`) followed by `validate.sh`, `call-web-app.sh`, `query-telemetry.sh` and `query-logs-and-metrics.sh`, and `deploy.sh` then `validate.sh` with `SystemAssigned` and with `UserAssigned`, have been validated against the LocalStack for Azure emulator; they have not been run against real Azure yet.

## Prerequisites

Before deploying this solution, ensure you have the following tools installed:

- [LocalStack for Azure](https://docs.localstack.cloud/azure/): Local Azure cloud emulator for development and testing
- [Visual Studio Code](https://code.visualstudio.com/): Code editor installed on one of the [supported platforms](https://code.visualstudio.com/docs/supporting/requirements#_platforms)
- [Docker](https://docs.docker.com/get-docker/): Container runtime required for LocalStack
- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli): Azure command-line interface
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/): LocalStack command-line interface (proxies the Azure CLI via `lstk az`)
- [Python](https://www.python.org/downloads/): Python runtime (version 3.12 or above)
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

Navigate to the `scripts` folder:

```bash
cd samples/web-app-managed-redis/python/scripts
```

Make the script executable:

```bash
chmod +x deploy.sh
```

Run the deployment script:

```bash
./deploy.sh
```

The script installs the `redisenterprise` extension of the Azure CLI, which provides the `az redisenterprise` commands, when it is missing. By default, the web app reaches the Azure Managed Redis database with its primary access key. To have it authenticate with Microsoft Entra ID instead, as a managed identity the database's `default` access policy is assigned to, with access keys authentication disabled on the database, set `MANAGED_IDENTITY_TYPE` to `SystemAssigned` or `UserAssigned`, and pass the same value to the validation script:

```bash
MANAGED_IDENTITY_TYPE=UserAssigned ./deploy.sh
MANAGED_IDENTITY_TYPE=UserAssigned ./validate.sh
```

When `MANAGED_IDENTITY_TYPE` changes between runs, the script deletes the access policy assignments of the database whose object id is not the current identity's (all of them without a managed identity), so the identity of an earlier run keeps no access.

See [Microsoft Entra ID authentication](../README.md#microsoft-entra-id-authentication).

## Validation

After deployment, you can use the `validate.sh` script to verify that all resources were created and configured correctly, with the same `MANAGED_IDENTITY_TYPE` as the deployment:

```bash
./validate.sh
```

It shows the resource group, the App Service plan, the web app, the Azure Managed Redis cluster and its database, the Log Analytics workspace, the Application Insights component and the resources of the group. With a managed identity, it checks that the identity has the `default` access policy on the database and that access keys authentication is disabled. It then adds an activity through the web app, finds it on the page and in the JSON API (`/api/activities`), and deletes it. On Azure, a new access policy assignment can take a few minutes to take effect, and the script retries meanwhile.

The `call-web-app.sh` script calls the web app through the emulator, on the host port Docker maps to its container, on the container's IP address and on its default host name. See [Test](../README.md#test).

## Telemetry, logs and metrics

Read the telemetry the web app sent to Application Insights and the logs and metrics the diagnostic settings sent to the workspace:

```bash
./query-telemetry.sh
./query-logs-and-metrics.sh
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

This will remove all Azure resources created by the CLI deployment script.

## Related Documentation

- [Azure CLI Documentation](https://docs.microsoft.com/en-us/cli/azure/)
- [LocalStack for Azure Documentation](https://docs.localstack.cloud/azure/)
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/)
- [lstk GitHub repository](https://github.com/localstack/lstk)
