# Bicep Deployment

This directory contains the Bicep template of the sample. For details about the architecture and the two variants, see [Virtual Machines with Private Link](../README.md).

## Prerequisites

- [LocalStack for Azure](https://docs.localstack.cloud/azure/)
- [Docker](https://docs.docker.com/get-docker/)
- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli) with [Bicep](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/install)
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/)
- An OpenSSH client with `ssh-keygen`

## Deployment

```bash
bash deploy.sh
FRONTEND_TYPE=LoadBalancer PREFIX=locallb bash deploy.sh
```

The script creates the resource group, generates the SSH key pair of the VMs' admin user, and validates and deploys `main.bicep` with `main.bicepparam`, which reads `PREFIX`, `SUFFIX`, `FRONTEND_TYPE`, `VM_SIZE` and the SSH public key from the environment.

`main.bicep` creates every resource through a module of the [modules](modules) folder: the network security group, the two NAT gateways, the two virtual networks, the Log Analytics workspace, the Azure Monitor Agent's managed identity, the data collection rule (whose data sources `../src/monitoring/data-sources.json` holds, read with `loadJsonContent`), the three VMs (the web VMs' custom data is `../src/server/cloud-init.yaml` and the client VM's is `../src/client/cloud-init.yaml`, both read with `loadFileAsBase64`, and the web VMs carry the Custom Script Extension, whose protected settings `../src/server/custom-script-settings.json` holds, read with `loadJsonContent`; each VM has the agent's identity, the Azure Monitor Agent extension and the rule's association), the Application Gateway with its WAF policy or the load balancer with its Private Link service, the private endpoint, the private DNS zone with its record, and Azure Bastion. In the `LoadBalancer` variant the load balancer comes first, because the web VMs' network interfaces join its backend pool; in the `ApplicationGateway` variant the gateway comes after the VMs, because its backend pool lists their private IP addresses.

## Testing

```bash
bash ../scripts/validate.sh
bash ../scripts/call-app.sh
bash ../scripts/query-logs-and-metrics.sh
```

Pass the same `PREFIX`, `SUFFIX` and `FRONTEND_TYPE` as the deployment. See [Testing](../README.md#testing).

## Cleanup

```bash
bash ../scripts/cleanup.sh
```
