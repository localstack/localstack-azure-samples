# Azure CLI Deployment

This directory contains the Azure CLI scripts of the sample. For details about the architecture and the two variants, see [Virtual Machines with Private Link](../README.md).

## Prerequisites

- [LocalStack for Azure](https://docs.localstack.cloud/azure/)
- [Docker](https://docs.docker.com/get-docker/)
- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli)
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/)
- An OpenSSH client with `ssh-keygen`

## Scripts

| Script | What it does |
| --- | --- |
| `deploy.sh` | Creates the resources of the variant named by `FRONTEND_TYPE` (`ApplicationGateway` or `LoadBalancer`) and skips those that already exist. |
| `validate.sh` | Checks the deployed resources, whichever method deployed them, and exits non-zero on any mismatch. |
| `call-app.sh` | Calls the application from the client VM through Azure Bastion until both web VMs have answered through Private Link. |
| `query-logs-and-metrics.sh` | Writes a demo error event to the syslog of each VM, then runs the KQL queries of the README on the Log Analytics workspace, retrying until each VM's Azure Monitor Agent has sent what they ask for. |
| `cleanup.sh` | Deletes the resource group and the generated SSH key pair. |

Legend: **Script** is the file in this folder; **What it does** is its effect. Every script reads `PREFIX` and `SUFFIX` (default `local` and `test`), and `deploy.sh` and `validate.sh` also read `FRONTEND_TYPE` (default `ApplicationGateway`). `deploy.sh` also reads `LOCATION` (default `westeurope`) and `VM_SIZE` (default `Standard_B1s`). `call-app.sh` reads `REQUEST_COUNT` (requests per attempt, default 10), `CALL_ATTEMPTS` (default 40) and `CALL_RETRY_SLEEP` (seconds between attempts, default 15). `query-logs-and-metrics.sh` reads `RETRY_COUNT` (default 40), `SLEEP` (seconds between attempts, default 15) and `SKIP_DEMO_EVENTS` (with `1` it writes no demo events). `cleanup.sh` reads `NO_WAIT`: with `1` it starts the deletion of the resource group and returns at once.

```bash
bash deploy.sh
bash validate.sh
bash call-app.sh
bash query-logs-and-metrics.sh
bash cleanup.sh

FRONTEND_TYPE=LoadBalancer PREFIX=locallb bash deploy.sh
FRONTEND_TYPE=LoadBalancer PREFIX=locallb bash validate.sh
PREFIX=locallb bash call-app.sh
PREFIX=locallb bash query-logs-and-metrics.sh
PREFIX=locallb bash cleanup.sh
```
