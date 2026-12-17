# Durable Functions on a Durable Task Scheduler with LocalStack for Azure (.NET)

This sample runs an order fulfillment workflow with [Durable Functions](https://learn.microsoft.com/azure/azure-functions/durable/durable-functions-overview) on a [Durable Task Scheduler](https://learn.microsoft.com/azure/durable-task/scheduler/durable-task-scheduler), against [LocalStack for Azure](https://docs.localstack.cloud/azure/) or real Azure. The orchestrations, activities and entities of the function app run on the scheduler, which the function app reaches with its managed identity. A [Python version](../python/README.md) of the sample runs the same workflow.

## Overview

The sample shows:

- **Fan-out/fan-in**: Every line of an order is reserved in parallel by an activity, and the orchestration continues once all of them have answered.
- **External events and durable timers**: An order whose total exceeds 100 waits for a manager's approval, raised as an external event, and is rejected when no approval arrives within five minutes.
- **Durable entities**: The stock of every product is an `inventory` entity, which the orchestration signals to remove the reserved quantities and the HTTP API signals to restock.
- **Durable Task Scheduler**: The task hub lives on a scheduler instead of the function app's storage account. The function app authenticates with its system-assigned managed identity, which holds the Durable Task Data Contributor role on the scheduler.
- **Task hub dashboard**: The task hub's dashboard shows every orchestration, its history and the entities.

## Architecture

```mermaid
flowchart LR
    client[HTTP client] -->|POST /api/orders| app[Function app<br/>system-assigned identity]
    app -->|gRPC, Entra token| dts[Durable Task Scheduler<br/>task hub: orders]
    dts --> app
    app --> storage[(Storage account<br/>Functions host state)]
    dashboard[Task hub dashboard] --> dts
```

- The function app runs on a Linux App Service plan of the Basic (B1) tier, with .NET 10 with the [isolated worker model](https://learn.microsoft.com/azure/azure-functions/dotnet-isolated-process-guide).
- The Durable Functions extension uses the NuGet packages `Microsoft.Azure.Functions.Worker.Extensions.DurableTask` and `Microsoft.Azure.Functions.Worker.Extensions.DurableTask.AzureManaged`, with the `azureManaged` storage provider selected in [`src/OrderFulfillment/host.json`](./src/OrderFulfillment/host.json). The `DURABLE_TASK_SCHEDULER_CONNECTION_STRING` app setting names the scheduler's endpoint with `Authentication=ManagedIdentity`, and `TASKHUB_NAME` names the task hub.
- The storage account holds only the Functions host's own state: the task hub's orchestrations, history and entities live on the scheduler.

## Orchestration

```mermaid
sequenceDiagram
    participant C as Client
    participant F as process_order
    participant A as reserve_item
    participant E as inventory entity
    participant P as charge_payment
    C->>F: POST /api/orders
    par every order line
        F->>A: reserve
    end
    F-)E: signal remove
    alt total > 100
        F->>F: wait for Approval or a 5-minute timer
        C->>F: POST /api/orders/{id}/approve
    end
    F->>P: charge
    F-->>C: GET /api/orders/{id}: Completed
```

The functions are described in [METHODS.md](./METHODS.md) and implemented in [`src/OrderFulfillment/OrderFunctions.cs`](./src/OrderFulfillment/OrderFunctions.cs).

## Prerequisites

- [Azure subscription](https://azure.microsoft.com/free/) to run the sample on Azure.
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) with the `durabletask` extension (`az extension add --name durabletask`; the deploy scripts install it).
- [LocalStack for Azure](https://docs.localstack.cloud/azure/) and the [lstk](https://docs.localstack.cloud/azure/getting-started/) CLI to run the sample locally.
- [Bicep](https://learn.microsoft.com/azure/azure-resource-manager/bicep/install) for the Bicep deployment and [Terraform](https://developer.hashicorp.com/terraform/install) for the Terraform deployment.
- [jq](https://jqlang.org/download/) and `zip`.
- [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0) to publish the function app.

## Deployment

Start the emulator and point the Azure CLI at it:

```bash
lstk start
lstk az start-interception
```

Then deploy the sample with one of the three methods:

| Method | Command | Details |
| ------ | ------- | ------- |
| Azure CLI | `bash scripts/deploy.sh` | [scripts/README.md](./scripts/README.md) |
| Bicep | `bash bicep/deploy.sh` | [bicep/README.md](./bicep/README.md) |
| Terraform | `bash terraform/deploy.sh` | [terraform/README.md](./terraform/README.md) |

Each method creates the `local-rg` resource group with the storage account, the scheduler `local-scheduler-test` with its task hub `orders`, the App Service plan and the function app `local-functionapp-test`, grants the function app's managed identity the Durable Task Data Contributor role on the scheduler, and deploys the code. The deploy scripts run `dotnet publish`, zip the published output and deploy it as is. Set `PREFIX` and `SUFFIX` to change the names.

To deploy to Azure instead, run `lstk az stop-interception` and sign in with `az login`. On Azure a deployment can end before the function app loads the new code, so each deploy script waits until the app lists its functions and restarts it once if it doesn't. The role assignment can also take a few minutes to reach the scheduler, and until it does every call that touches an orchestration or an entity answers HTTP 500.

## Run the workflow

```bash
bash scripts/call-orchestrations.sh
```

The script waits until reading a product's stock succeeds, which on Azure covers the role assignment's delay, then restocks two products, submits a small order that completes at once, submits a large order, approves it when it waits for its approval, and reads the stock the inventory entities hold:

```text
Small order [order-small-1797535251] fulfilled: {"orderId":"small-1797535251","status":"completed","total":40,"receipt":"receipt-small-1797535251"}
Large order [order-large-1797535251] awaits its approval: {"stage":"awaiting-approval","total":520}
Large order [order-large-1797535251] successfully approved
Large order [order-large-1797535251] fulfilled: {"orderId":"large-1797535251","status":"completed","total":520,"receipt":"receipt-large-1797535251"}
Product [keyboard] has [46] units in stock
Product [monitor] has [48] units in stock
```

`bash scripts/validate.sh` lists the resources, the scheduler's endpoint, the task hub's dashboard URL and the role assignment.

## Task hub dashboard

Open the task hub's dashboard to see the orchestrations, their history, and the inventory entities:

```bash
az durabletask taskhub show \
  --name orders \
  --scheduler-name local-scheduler-test \
  --resource-group local-rg \
  --query properties.dashboardUrl \
  --output tsv
```

On Azure the dashboard needs the Durable Task Data Contributor role for your own account on the scheduler or task hub.

## Clean up

```bash
az group delete --name local-rg --yes --no-wait
```

## References

- [Durable Task Scheduler](https://learn.microsoft.com/azure/durable-task/scheduler/durable-task-scheduler)
- [Configure a Durable Functions app to use the Durable Task Scheduler](https://learn.microsoft.com/azure/durable-task/scheduler/quickstart-durable-task-scheduler)
- [Configure managed identity for Durable Task Scheduler](https://learn.microsoft.com/azure/durable-task/scheduler/durable-task-scheduler-identity)
- [Durable entities](https://learn.microsoft.com/azure/azure-functions/durable/durable-functions-entities)
- [LocalStack for Azure](https://docs.localstack.cloud/azure/)
