# Azure CLI Deployment

This directory contains Bash scripts for deploying and validating the sample using the `lstk` CLI. For details about the sample application, see [Azure Web App with Azure Database for PostgreSQL flexible server](../README.md).

## Prerequisites

- [LocalStack for Azure](https://docs.localstack.cloud/azure/)
- [Docker](https://docs.docker.com/get-docker/)
- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli) + [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/)
- [.NET SDK 10.0](https://dotnet.microsoft.com/en-us/download/dotnet/10.0)
- [PostgreSQL client (`psql`)](https://www.postgresql.org/download/)
- [`jq`](https://jqlang.org/)

```bash
brew install localstack/tap/lstk   # or: npm install -g @localstack/lstk
```

## Architecture Overview

[`deploy.sh`](deploy.sh) provisions the same resources as the Bicep and Terraform variants but with raw `az` commands:

1. [Azure Resource Group](https://learn.microsoft.com/en-us/azure/azure-resource-manager/management/manage-resource-groups-cli).
2. [Azure Log Analytics Workspace](https://learn.microsoft.com/azure/azure-monitor/logs/log-analytics-overview), with a diagnostic setting that sends the audit records of the queries run on the workspace to the workspace itself.
3. [Azure Application Insights](https://learn.microsoft.com/en-us/azure/azure-monitor/app/app-insights-overview): workspace-based, it stores the telemetry of the web app in the Log Analytics workspace.
4. [Network Security Groups](https://learn.microsoft.com/en-us/azure/virtual-network/network-security-groups-overview) for both subnets.
5. [Azure NAT Gateway](https://learn.microsoft.com/azure/nat-gateway/nat-overview).
6. [Azure Virtual Network](https://learn.microsoft.com/azure/virtual-network/virtual-networks-overview) with:
   - *app-subnet*: delegated to `Microsoft.Web/serverFarms` (with NAT gateway).
   - *pe-subnet*: hosts the Private Endpoint (no delegation; `disable-private-endpoint-network-policies=true`).
7. [Azure Database for PostgreSQL flexible server](https://learn.microsoft.com/en-us/azure/postgresql/flexible-server/overview): public-access mode, `Burstable / Standard_B1ms`, version 16, 32 GiB, HA disabled. With a permissive `AllowAllIPs` firewall rule.
8. The `PlannerDB` [database](https://learn.microsoft.com/en-us/azure/postgresql/flexible-server/concepts-servers).
9. [Azure Private DNS Zone](https://learn.microsoft.com/azure/dns/private-dns-privatednszone) `privatelink.postgres.database.azure.com`, linked to the VNet.
10. [Azure Private Endpoint](https://learn.microsoft.com/azure/private-link/private-endpoint-overview) targeting the PG server with group `postgresqlServer`, plus the DNS-zone group that auto-registers the A record.
11. A separate application role (`testuser`) created via `psql`, with the minimum schema privileges on `PlannerDB`.
12. The `activities` table and nine seeded sample activities, such as *Visit the Leaning Tower in Pisa*.
13. [Azure App Service Plan](https://learn.microsoft.com/en-us/azure/app-service/overview-hosting-plans).
14. [Azure Web App](https://learn.microsoft.com/en-us/azure/app-service/overview) with regional VNet integration into *app-subnet*, configured with `PG_HOST`, `PG_PORT`, `PG_USER=testuser`, `PG_PASSWORD`, `PG_DATABASE`, `LOGIN_NAME`, `WEBSITES_PORT`. The app setting `APPLICATIONINSIGHTS_CONNECTION_STRING` holds the connection string of the Application Insights resource.

The Web App uses `testuser` — the server-admin login is never written into the Web App's app settings. Use [`validate.sh`](validate.sh) after `deploy.sh` to inspect each Azure resource.

## Usage

```bash
# default secrets
bash deploy.sh

# override secrets via env vars
PG_ADMIN_PASSWORD='<admin-password>' \
PG_APP_PASSWORD='<app-password>' \
bash deploy.sh

# inspect what was deployed
bash validate.sh

# read the telemetry the web app sent to Application Insights
bash query-telemetry.sh

# read the logs and metrics the diagnostic settings sent to the workspace
bash query-logs-and-metrics.sh
```

`deploy.sh` accepts the following environment overrides:

| Env var              | Default            | Description                                   |
| -------------------- | ------------------ | --------------------------------------------- |
| `PG_ADMIN_USER`      | `pgadmin`          | Server administrator login                     |
| `PG_ADMIN_PASSWORD`  | `P@ssw0rd1234!`    | Server administrator password (sensitive)      |
| `PG_DATABASE_NAME`   | `PlannerDB`        | Application database                           |
| `PG_APP_USER`        | `testuser`         | Application role used by the Web App           |
| `PG_APP_PASSWORD`    | `TestP@ssw0rd123`  | Password for the application role              |
| `DEPLOY_APP`         | `1`                | Set to `0` to skip the zip deployment step     |

The script uses [`call-web-app.sh`](call-web-app.sh) (unchanged from the source sample) to demonstrate four ways of hitting the Web App from outside the emulator.

## Related Documentation

- [LocalStack for Azure Documentation](https://docs.localstack.cloud/azure/)
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/)
- [lstk GitHub repository](https://github.com/localstack/lstk)
