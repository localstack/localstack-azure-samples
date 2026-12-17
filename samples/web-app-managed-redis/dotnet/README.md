# Azure Web App with Azure Managed Redis

This sample demonstrates an ASP.NET Core Razor Pages single-page web application called *Vacation Planner* hosted on an [Azure Web App](https://learn.microsoft.com/en-us/azure/app-service/overview). The app runs on an Azure App Service Plan and stores the activities of its user in a Redis hash, one field per activity, in the database of an [Azure Managed Redis](https://learn.microsoft.com/en-us/azure/redis/overview) cluster. It reaches the database with [StackExchange.Redis](https://stackexchange.github.io/StackExchange.Redis/), over TLS, with the database's access key or, passwordless, with a managed identity through Microsoft Entra ID.

Every `run-samples.sh` entry of the .NET sample has been validated against the LocalStack for Azure emulator: the Azure CLI scripts with `MANAGED_IDENTITY_TYPE` set to `None`, `SystemAssigned` and `UserAssigned`, and the Bicep and Terraform deployments with `SystemAssigned` and `UserAssigned`; the sample has not been run against real Azure yet.

## Architecture

The following diagram illustrates the architecture of the solution:

```mermaid
%%{init: {"flowchart": {"nodeSpacing": 50, "rankSpacing": 70}}}%%
flowchart LR
    client((Client))

    subgraph plan["App Service plan (B1, Linux)"]
        webapp["Web App<br/>ASP.NET Core · Vacation Planner<br/>GET / · POST / · POST /delete/{id}<br/>GET /api/activities"]
    end

    identity["Managed identity<br/>system-assigned or user-assigned"]
    entra["Microsoft Entra ID"]

    subgraph redis["Azure Managed Redis (Balanced_B0)"]
        database[("default database<br/>TLS · EnterpriseCluster<br/>hash vacationplanner:activities:{user}")]
        policy["Access policy assignment<br/>default policy → object id"]
        policy -.->|"authorizes"| database
    end

    insights["Application Insights<br/>workspace-based"]
    workspace[("Log Analytics<br/>workspace")]
    insights -->|"stores its telemetry in"| workspace

    client -->|"1: HTTPS"| webapp
    webapp -.->|"assigned"| identity
    identity -->|"2: token for redis.azure.com"| entra
    webapp -->|"3: AUTH object id + token<br/>(or the access key)<br/>HSET · HGETALL · HDEL"| database
    webapp -->|"requests · dependencies · traces<br/>custom events · custom metrics"| insights
    webapp -. "diagnostic settings:<br/>resource logs · platform metrics" .-> workspace
    redis -. "diagnostic settings:<br/>ConnectionEvents · AllMetrics" .-> workspace
    plan -.-> workspace

    style plan fill:#ffffff,stroke:#999999,color:#333333
    style redis fill:#ffffff,stroke:#999999,color:#333333
```

- **Azure Web App**: Hosts the ASP.NET Core application, which serves the page of the activities and their JSON API (`/api/activities`)
- **Azure App Service Plan**: Provides compute resources for the web app
- **Azure Managed Redis**: A `Balanced_B0` cluster whose `default` database stores the activities. Clients connect over TLS, on the host name of the cluster and the port of the database. The database uses the `EnterpriseCluster` clustering policy, which serves every key on one endpoint, so a client that is not cluster-aware, as the app's is, reaches all of them
- **Managed identity**: The web app authenticates to the database with Microsoft Entra ID, as a system-assigned or user-assigned managed identity that the database's `default` access policy is assigned to, instead of the access key. The Bicep and Terraform deployments always use one, the Azure CLI scripts with `MANAGED_IDENTITY_TYPE=SystemAssigned` or `UserAssigned`. See [Microsoft Entra ID authentication](#microsoft-entra-id-authentication)
- **Azure Log Analytics workspace**: Centralizes the diagnostic logs and metrics of the web app, its plan, the Azure Managed Redis cluster and its database, the telemetry of Application Insights, and the audit records of the queries run on it
- **Azure Application Insights**: A workspace-based resource that collects the requests, the calls to Azure Managed Redis, the log records, the exceptions, the custom events and the custom metric of the web app, which the Microsoft OpenTelemetry Distro sends to the connection string of the `APPLICATIONINSIGHTS_CONNECTION_STRING` app setting. See [Application Insights](#application-insights)

## Prerequisites

- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/)
- [Azure Subscription](https://azure.microsoft.com/free/)
- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli)
- [Terraform](https://developer.hashicorp.com/terraform/downloads), if you plan to install the sample via Terraform.
- [.NET SDK 10.0](https://dotnet.microsoft.com/en-us/download/dotnet/10.0)
- [ASP.NET Core](https://learn.microsoft.com/en-us/aspnet/core/)
- [jq](https://jqlang.org/), used by the validation script

> [!IMPORTANT]
> **Macs with Apple silicon**: this sample deploys a web app from code. The emulator builds it with Microsoft's Oryx build image and runs it on an Oryx runtime image, and Microsoft publishes both for amd64 only ([microsoft/Oryx#2133](https://github.com/microsoft/Oryx/issues/2133) asks for arm64).
> On a Mac with Apple silicon they run only under Docker Desktop's amd64 emulation: in Docker Desktop's settings, under **General**, select the **Apple Virtualization framework** as the Virtual Machine Manager and turn on **Use Rosetta for x86_64/amd64 emulation on Apple Silicon**.
> Under QEMU, which Docker Desktop uses otherwise (Rosetta off, or Docker VMM, which has no Rosetta), the sample is not expected to work: Oryx is a .NET app, and [.NET does not support QEMU](https://github.com/dotnet/core/blob/main/release-notes/8.0/supported-os.md).
> The sample does not run on an arm64 Linux host without amd64 emulation.

## Deployment

Set up the Azure emulator using the LocalStack for Azure Docker image. Before starting, ensure you have a valid `LOCALSTACK_AUTH_TOKEN` to access the Azure emulator. Refer to the [Auth Token guide](https://docs.localstack.cloud/getting-started/auth-token/) to obtain your Auth Token and set it in the `LOCALSTACK_AUTH_TOKEN` environment variable. The Azure Docker image is available on the [LocalStack Docker Hub](https://hub.docker.com/r/localstack/localstack-azure). To pull the image, execute:

```bash
docker pull localstack/localstack-azure
```

Start the LocalStack Azure emulator by running:

```bash
# Set the authentication token
export LOCALSTACK_AUTH_TOKEN=<your_auth_token>

# Start the LocalStack Azure emulator
lstk start --type azure

# Route all Azure CLI calls to the LocalStack Azure emulator
lstk az start-interception
```

Deploy the application to LocalStack for Azure using:

- [Azure CLI Deployment](./scripts/README.md)
- [Bicep Deployment](./bicep/README.md)
- [Terraform Deployment](./terraform/README.md)

> [!NOTE]
> When you deploy the application to LocalStack for Azure for the first time, the initialization process involves downloading and building Docker images. This is a one-time operation—subsequent deployments will be significantly faster. Depending on your internet connection and system resources, this initial setup may take several minutes.

### Microsoft Entra ID authentication

The web app reaches the Azure Managed Redis database either with the database's primary access key, in the `AZURE_REDIS_ACCESS_KEY` app setting, or with [Microsoft Entra ID](https://learn.microsoft.com/en-us/azure/redis/entra-for-authentication), as a managed identity that the database's built-in `default` access policy, which grants every command on every key, is assigned to, with no key anywhere. `MANAGED_IDENTITY_TYPE` picks one:

| Deployment | `MANAGED_IDENTITY_TYPE` | Default |
| --- | --- | --- |
| [Azure CLI](./scripts/README.md) | `None` (the access key), `SystemAssigned` or `UserAssigned` | `None` |
| [Bicep](./bicep/README.md) | `SystemAssigned` or `UserAssigned` | `UserAssigned` |
| [Terraform](./terraform/README.md) | `SystemAssigned` or `UserAssigned` | `UserAssigned` |

The three deployments give the resources the same names, so the validation script checks any of them. Pass it the same `MANAGED_IDENTITY_TYPE`:

```bash
# Azure CLI, with the web app's system-assigned identity
MANAGED_IDENTITY_TYPE=SystemAssigned bash scripts/deploy.sh
MANAGED_IDENTITY_TYPE=SystemAssigned bash scripts/validate.sh

# Bicep, with a user-assigned identity (for Terraform, run terraform/deploy.sh)
MANAGED_IDENTITY_TYPE=UserAssigned bash bicep/deploy.sh
MANAGED_IDENTITY_TYPE=UserAssigned bash scripts/validate.sh
```

The deployments create the resources in West Europe. Set `LOCATION` to use another region, for example when Azure answers `CacheCapacityUnavailable` because the Azure Managed Redis SKU has no capacity left there: `LOCATION=swedencentral bash scripts/deploy.sh`.

With a managed identity, each deployment:

- gives the web app a system-assigned managed identity, or creates a user-assigned managed identity, assigns it to the web app, and passes its client id in the `AZURE_CLIENT_ID` app setting
- assigns the database's `default` access policy to the identity's object (principal) id. It's an access policy assignment of the database itself, not an Azure RBAC role assignment: the Azure CLI scripts run `az redisenterprise database access-policy-assignment create`, the Bicep template deploys a `Microsoft.Cache/redisEnterprise/databases/accessPolicyAssignments` resource ([managed-redis-access-policy-assignment.bicep](./bicep/modules/managed-redis-access-policy-assignment.bicep)), and the Terraform configuration an `azurerm_managed_redis_access_policy_assignment` resource ([managed_redis_access_policy_assignment](./terraform/modules/managed_redis_access_policy_assignment))
- disables access keys authentication on the database, so that nothing can authenticate with a key

Without a key, the app configures its `ConnectionMultiplexer` with [Microsoft.Azure.StackExchangeRedis](https://github.com/Azure/Microsoft.Azure.StackExchangeRedis) (see [RedisActivityStore.cs](./src/Services/RedisActivityStore.cs)). It gets a token for the `https://redis.azure.com/.default` scope from `DefaultAzureCredential`, which uses the web app's managed identity, on Azure and in the emulator alike, and sends `AUTH <object id> <token>`, renewing the token before it expires:

```csharp
var configuration = new ConfigurationOptions
{
    EndPoints = { { options.Host, options.Port } },
    Ssl = true,
    AbortOnConnectFail = false,
};
await configuration.ConfigureForAzureWithTokenCredentialAsync(new DefaultAzureCredential());
var connection = await ConnectionMultiplexer.ConnectAsync(configuration);
```

The validation script checks the access policy assignment and that access keys authentication is disabled, and, whatever the authentication, adds an activity through the web app, finds it on its page and in its JSON API, and deletes it. On Azure, a new access policy assignment can take a few minutes to take effect: the app retries its first access to the database for two minutes, and the validation script retries meanwhile.

The emulator lets in a token it issued whose object id an assignment of the `default` access policy names, and answers any other `AUTH` with `WRONGPASS`, as Azure does. With access keys authentication disabled, an `AUTH` with a key fails too.

## Test

1. Retrieve the host port Docker maps to the port the Web App listens on in its container, for example with `docker port <container-name>` (the container's name starts with `ls-<web-app-name>`). Do not assume port 80: the app listens on the port its `WEBSITES_PORT` app setting names, when it has one.
2. Open a web browser and navigate to `http://localhost:<published-port>`.
3. If the deployment was successful, you will see the following user interface for adding and removing activities. `http://localhost:<published-port>/api/activities` returns them as JSON, and `/health` answers whether the app reaches the database:

![The Vacation Planner user interface](./images/vacation-planner.png)

You can use the `call-web-app.sh` Bash script below to call the web app. The script demonstrates four methods for calling web apps:

1. **Through the LocalStack for Azure emulator**: Call the web app via the emulator using its default host name. The emulator acts as a proxy to the web app.
2. **Via localhost and host port mapped to the container's port**: Use `127.0.0.1` with the host port mapped to the container's port `80`.
3. **Via container IP address**: Use the app container's IP address on port `80`. This technique is only available when accessing the web app from the Docker host machine.
4. **Via the default hostname**: Call the web app via the default hostname `<web-app-name>.azurewebsites.azure.localhost.localstack.cloud:4566`.

On Azure, where the web app runs in no container on your machine, the script calls its default host name over HTTPS instead, and retries while the web app starts.

## Application Insights

The web app sends its telemetry to `<prefix>-insights-<suffix>`, a workspace-based [Application Insights](https://learn.microsoft.com/en-us/azure/azure-monitor/app/app-insights-overview) resource that stores it in the `<prefix>-log-analytics-<suffix>` workspace. The deploy script sets the `APPLICATIONINSIGHTS_CONNECTION_STRING` app setting to the connection string of the resource, and the application turns on the [Microsoft OpenTelemetry Distro](https://learn.microsoft.com/en-us/azure/azure-monitor/app/opentelemetry-enable?tabs=aspnetcore) when the setting is present. The application also sends a [custom event](https://learn.microsoft.com/en-us/azure/azure-monitor/app/opentelemetry-add-modify#send-custom-events) for each activity it adds, updates or deletes, counts these operations in the `activities` [custom metric](https://learn.microsoft.com/en-us/azure/azure-monitor/app/opentelemetry-add-modify#add-custom-metrics), and logs the exceptions it catches:

```csharp
if (!string.IsNullOrEmpty(builder.Configuration["APPLICATIONINSIGHTS_CONNECTION_STRING"]))
{
    builder.Services.ConfigureOpenTelemetryMeterProvider(
        (_, meterProvider) => meterProvider.AddMeter(ActivityTelemetry.MeterName));
    builder.Services.ConfigureOpenTelemetryTracerProvider(
        tracerProvider => tracerProvider.AddRedisInstrumentation());
    builder.UseMicrosoftOpenTelemetry(options =>
    {
        options.Exporters = ExportTarget.AzureMonitor;
    });
}

// Services/RedisActivityStore.cs: the connection's commands become dependencies
var connection = await ConnectionMultiplexer.ConnectAsync(configuration);
instrumentation?.AddConnection(connection);

// Services/ActivityTelemetry.cs
public static void Track(ILogger logger, string eventName, string operation, string activityId)
{
    logger.LogInformation("{microsoft.custom_event.name} {activity.id}", eventName, activityId);
    Activities.Add(1, new KeyValuePair<string, object?>("operation", operation));
}
```

The distro does not trace StackExchange.Redis, so the application adds the [Redis instrumentation](https://www.nuget.org/packages/OpenTelemetry.Instrumentation.StackExchangeRedis) of OpenTelemetry to the distro's tracer provider, and the store hands it its connection once it connects: each Redis command (`HSET`, `HGETALL`, `HDEL`) arrives as a dependency.

The workspace keeps the telemetry in these tables:

| Table             | What the web app sends                                                                                                   |
| ----------------- | ------------------------------------------------------------------------------------------------------------------------ |
| `AppRequests`     | The requests it serves, such as `GET /`                                                                                  |
| `AppDependencies` | Its calls to Azure Managed Redis, one per command                                                                        |
| `AppTraces`       | The records of its loggers                                                                                               |
| `AppEvents`       | The `ActivityAdded`, `ActivityUpdated` and `ActivityDeleted` custom events, with the id of the activity in `activity.id` |
| `AppMetrics`      | The `activities` custom metric, with the operation (`add`, `update` or `delete`) in `operation`                          |
| `AppExceptions`   | The exceptions it logs, with their stack trace, when a call to Azure Managed Redis fails                                 |

[`scripts/query-telemetry.sh`](./scripts/query-telemetry.sh) calls the web app, adds an activity, and reads the tables back, retrying until their records arrive. When the custom metric is three minutes late, it adds another activity once a minute: the web app exports its metrics once a minute, and on Azure the restart that follows a deployment can stop it before it exported the point of the first activity. It shows the exceptions without waiting for them: a healthy run has none.

### Query the telemetry on the Logs page

Besides the custom events, the web app logs a trace at the end of each operation on the activities, with the id of the activity: `Activities read: <count>` when it reads the list, `Activity added: <id> (<text>)`, `Activity updated: <id> (<text>)` and `Activity deleted: <id>`. An update or a delete that finds no activity logs the warning `Activity not found: <id>`, and a failure logs the exception with its stack trace. The traces use message templates, so the values in braces, such as `ActivityId`, `Activity` and `Count`, also reach the `customDimensions` column. [`scripts/query-telemetry.sh`](./scripts/query-telemetry.sh) waits for the `Activity added` trace of the activity it adds.

To query the telemetry yourself, open the `<prefix>-insights-<suffix>` Application Insights resource and select **Logs** under **Monitoring**:

- On Azure, open the resource in the [Azure portal](https://portal.azure.com).
- On the emulator, open the emulated Azure portal at `http://localhost:4566/_localstack/portal/` (see [Azure Portal Emulator](https://docs.localstack.cloud/azure/developer-tools/portal/)) and select **Sign in**: the sign-in is a mock and asks for no credentials. Then select **Resource groups**, `local-rg`, the `local-insights-test` resource and **Logs**.

Type a query in the [Kusto Query Language](https://docs.localstack.cloud/azure/developer-tools/kusto-query-language/) (KQL) and select **Run**: the **Results** tab lists the records, and the **Chart** tab draws the chart of a query that ends with `render`. The Logs page of an Application Insights resource reads the classic Application Insights tables, which hold the same records as the tables of the Log Analytics workspace under other names:

| Application Insights | Log Analytics workspace | Records                                       |
| -------------------- | ----------------------- | --------------------------------------------- |
| `requests`           | `AppRequests`           | The requests the web app serves               |
| `dependencies`       | `AppDependencies`       | The calls to other services                   |
| `traces`             | `AppTraces`             | The records of the loggers                    |
| `exceptions`         | `AppExceptions`         | The exceptions logged, with their stack trace |
| `customEvents`       | `AppEvents`             | The custom events                             |
| `customMetrics`      | `AppMetrics`            | The custom metrics                            |

Their columns are renamed too, for example `timestamp` (`TimeGenerated`), `name` (`Name`), `success` (`Success`), `duration` (`DurationMs`), `resultCode` (`ResultCode`), `operation_Id` (`OperationId`), `operation_Name` (`OperationName`), `cloud_RoleName` (`AppRoleName`), `severityLevel` (`SeverityLevel`), `message` (`Message`), `type` (`ExceptionType`), `valueSum` (`Sum`) and `customDimensions` (`Properties`). To run the queries below on the workspace, with its **Logs** page or `az monitor log-analytics query`, use the names in parentheses.

The `customDimensions` column holds the custom properties of each record: the `ActivityAdded`, `ActivityUpdated` and `ActivityDeleted` events carry the id of the activity in `activity.id`, and the `activities` metric carries the operation in `operation`. Read a property with `tostring(customDimensions["<name>"])`, for example in the latest `ActivityAdded` events:

```kusto
customEvents
| where timestamp > ago(1h) and name == "ActivityAdded"
| project timestamp, ActivityId = tostring(customDimensions["activity.id"])
| order by timestamp desc
```

These queries read the telemetry and draw charts of it:

- **Requests and failures over time.** The requests and the failed requests (`success == false`) in 5-second buckets, to spot traffic spikes and error regressions:

  ```kusto
  requests
  | where timestamp > ago(6h)
  | summarize
      TotalRequests = count(),
      FailedRequests = countif(success == false)
      by bin(timestamp, 5s)
  | render timechart
  ```

- **Latency percentiles per endpoint.** The 50th, 95th and 99th percentiles of the duration of each endpoint, which show the slow requests that an average hides:

  ```kusto
  requests
  | where timestamp > ago(24h)
  | summarize
      RequestCount = count(),
      P50_ms = percentile(duration, 50),
      P95_ms = percentile(duration, 95),
      P99_ms = percentile(duration, 99)
      by name
  | where RequestCount > 1
  | top 10 by P95_ms desc
  | project name, P50_ms, P95_ms, P99_ms
  | render columnchart
  ```

- **Status codes over time.** The `2xx`, `4xx` and `5xx` responses over time, to tell client errors from server faults:

  ```kusto
  requests
  | where timestamp > ago(12h)
  | extend StatusBucket = strcat(substring(resultCode, 0, 1), "xx")
  | summarize Count = count() by bin(timestamp, 15m), StatusBucket
  | render columnchart with (kind=stacked)
  ```

- **Top exceptions.** The exceptions by type and by the operation that raised them, to find the most frequent failures:

  ```kusto
  exceptions
  | where timestamp > ago(24h)
  | summarize ExceptionCount = count() by type, operation_Name
  | top 10 by ExceptionCount desc
  | render barchart
  ```

- **Traces by severity.** The records of the loggers by severity level (`0` Verbose, `1` Information, `2` Warning, `3` Error, `4` Critical), to catch a storm of warnings before requests start failing:

  ```kusto
  traces
  | where timestamp > ago(6h)
  | extend Severity = case(
      severityLevel == 0, "Verbose",
      severityLevel == 1, "Information",
      severityLevel == 2, "Warning",
      severityLevel == 3, "Error",
      severityLevel == 4, "Critical",
      "Unknown")
  | summarize LogCount = count() by bin(timestamp, 5m), Severity
  | render areachart with (kind=stacked)
  ```

- **The deletes.** The delete requests:

  ```kusto
  requests
  | where name startswith "POST delete/"
  | project timestamp, name
  ```

- **Traces that start with a text.** The traces of the last 30 minutes whose message starts with a given text, here the confirmations of the activities added:

  ```kusto
  let text = "Activity added";
  traces
  | where timestamp > ago(30m) and message startswith text
  | project timestamp, message
  ```

- **Requests by name.** The number of requests of each name:

  ```kusto
  requests
  | summarize Count = count() by Name = name
  | render scatterchart
  ```

- **Custom events per minute.** The custom events per minute, by name:

  ```kusto
  customEvents
  | summarize Count = count() by bin(timestamp, 1m), Name = name
  | render timechart
  ```

- **Custom metric.** The `activities` custom metric per minute, by operation (`add`, `update`, `delete`):

  ```kusto
  customMetrics
  | where timestamp > ago(6h) and name == "activities"
  | summarize Total = sum(valueSum) by bin(timestamp, 1m), Operation = tostring(customDimensions["operation"])
  | render columnchart with (kind=stacked)
  ```

## Logs and metrics

The web app, its App Service plan, the Azure Managed Redis cluster and its database each have a diagnostic setting that sends their resource logs, their platform metrics or both to the `<prefix>-log-analytics-<suffix>` Log Analytics workspace, and the workspace has one that sends the audit records of the queries run on it (`Audit`, table `LAQueryLogs`) to itself. The Application Insights resource has none: its telemetry is already in the workspace it's based on, and a diagnostic setting of a workspace-based Application Insights resource [can't send to that workspace](https://learn.microsoft.com/en-us/azure/azure-monitor/app/export-telemetry#diagnostic-settings-based-export). Two of the resources record what the application does:

| Resource                        | Log categories                                                                                                                                                                  | Tables in the workspace                | What the application leaves there                                                     |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------- | ------------------------------------------------------------------------------------- |
| Web App                         | `AppServiceHTTPLogs`, `AppServiceConsoleLogs`, `AppServicePlatformLogs`, `AppServiceAppLogs`, `AppServiceAuditLogs`, `AppServiceIPSecAuditLogs`, `AppServiceAuthenticationLogs` | One table per category, named after it | The requests it serves, its console output and the start of its container             |
| Azure Managed Redis database    | `ConnectionEvents`                                                                                                                                                              | `REDConnectionEvents`                  | The connections the app opens and closes, and its authentications, with their results |

The diagnostic setting of the cluster sends its platform metrics (`AllMetrics`); a database has no metrics of its own. The setting of the database writes to the resource-specific table, which Microsoft recommends over the shared `AzureDiagnostics` table: the deploy script passes `--export-to-resource-specific true`. The platform metrics of the web app and of its plan land in the `AzureMetrics` table.

[`scripts/query-logs-and-metrics.sh`](./scripts/query-logs-and-metrics.sh) shows the diagnostic settings, calls the web app and reads these tables back, retrying until their records arrive, then reads the same platform metrics from the Azure Monitor metrics API. On Azure the first records of a new diagnostic setting can take up to 90 minutes: raise `RETRY_COUNT` there. On Azure the script reads the exported platform metrics (`AzureMetrics`) only once: Azure exports them late and irregularly, so the script shows those that arrived and notes how many are still missing, without failing.

The LocalStack emulator stores the diagnostic settings of the cluster and of the database, but it records no connection events and defines no platform metrics for Azure Managed Redis: the script shows `REDConnectionEvents` without waiting for records, and reads the metrics of the cluster (`cachehits`, `cachemisses`, `totalcommandsprocessed`) on Azure only.

## Azure Managed Redis tooling

The [`redisenterprise` extension](https://learn.microsoft.com/en-us/cli/azure/redisenterprise) of the Azure CLI checks that a client reaches the database with an access key, when access keys authentication is enabled. Pass the host name with the port, which the emulator reports in place of Azure's `10000`:

```bash
HOST_NAME=$(az redisenterprise show --resource-group local-rg --name local-webapp-redis-test --query hostName --output tsv)
PORT=$(az redisenterprise database show --resource-group local-rg --cluster-name local-webapp-redis-test --query port --output tsv)
ACCESS_KEY=$(az redisenterprise database list-keys --resource-group local-rg --cluster-name local-webapp-redis-test --query primaryKey --output tsv)
az redisenterprise test-connection --host "$HOST_NAME:$PORT" --access-key "$ACCESS_KEY"
```

[redis-cli](https://redis.io/docs/latest/develop/tools/cli/) connects the same way, over TLS, and shows the activities the web app stored:

```bash
redis-cli -h "$HOST_NAME" -p "$PORT" --tls -a "$ACCESS_KEY" HGETALL vacationplanner:activities:alex
```

With a managed identity, access keys authentication is disabled: run `az redisenterprise database update --resource-group local-rg --cluster-name local-webapp-redis-test --access-keys-auth Enabled` first, or authenticate as your own Microsoft Entra identity, with your object id as the user and a token from `az account get-access-token --scope https://redis.azure.com/.default` as the password, after assigning yourself the `default` access policy.

## References

- [Azure Web Apps Documentation](https://learn.microsoft.com/en-us/azure/app-service/)
- [Azure Managed Redis Documentation](https://learn.microsoft.com/en-us/azure/redis/)
- [Use Microsoft Entra ID for cache authentication with Azure Managed Redis](https://learn.microsoft.com/en-us/azure/redis/entra-for-authentication)
- [StackExchange.Redis](https://stackexchange.github.io/StackExchange.Redis/) and [Microsoft.Azure.StackExchangeRedis](https://github.com/Azure/Microsoft.Azure.StackExchangeRedis)
- [Quickstart: Deploy an ASP.NET web app to Azure App Service](https://learn.microsoft.com/en-us/azure/app-service/quickstart-dotnetcore?pivots=development-environment-cli)
- [Azure Identity client library for .NET](https://learn.microsoft.com/en-us/dotnet/api/overview/azure/identity-readme)
- [LocalStack for Azure](https://docs.localstack.cloud/azure/)
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/)
- [lstk GitHub repository](https://github.com/localstack/lstk)
