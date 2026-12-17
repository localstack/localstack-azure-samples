# Terraform Deployment

This directory contains the Terraform configuration of the sample. For details about the architecture and the two variants, see [Virtual Machines with Private Link](../README.md).

## Prerequisites

- [LocalStack for Azure](https://docs.localstack.cloud/azure/)
- [Docker](https://docs.docker.com/get-docker/)
- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli)
- [Terraform](https://developer.hashicorp.com/terraform/downloads)
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/)
- An OpenSSH client with `ssh-keygen`

## Deployment

```bash
# Application Gateway variant
bash deploy.sh
# or the load balancer variant
FRONTEND_TYPE=LoadBalancer bash deploy.sh
```

Terraform keeps one state file in this folder, so it holds one deployment at a time: running `deploy.sh` again with another `FRONTEND_TYPE` or `PREFIX` replaces the deployment it already holds. Remove it first with `bash ../scripts/cleanup.sh` and `rm -f terraform.tfstate*`. To keep both deployments, copy only the configuration into a folder next to this one, so that the copy starts with no state (`deploy.sh` reads `../keys` and `main.tf` reads `../src`), and run it with another `PREFIX`, so that it creates its own resource group:

```bash
mkdir ../terraform-lb && cp *.tf deploy.sh ../terraform-lb/
cd ../terraform-lb && FRONTEND_TYPE=LoadBalancer PREFIX=locallb bash deploy.sh
```

The script generates the SSH key pair of the VMs' admin user, then runs `terraform init`, `plan` and `apply` with the `prefix`, `suffix`, `location`, `frontend_type`, `vm_size` (from `VM_SIZE`), `admin_username` and `ssh_public_key` variables. When the Azure CLI is on the LocalStack cloud, it exports `ARM_METADATA_HOSTNAME` (read from the cloud's resource manager endpoint) and the emulator's subscription id, which point the `azurerm` provider at the emulator; on real Azure it uses the subscription the Azure CLI is signed in to.

`main.tf` declares the resources of both variants; `count` on the Application Gateway, WAF policy and gateway subnet, or on the load balancer, its probe, rule, pool associations and Private Link service, keeps those of the other variant out. The private DNS record takes the private endpoint's address from `private_service_connection[0].private_ip_address`. The data collection rule reads its data sources from `../src/monitoring/data-sources.json` with `jsondecode(file(...))`, and the Azure Monitor Agent extension and the rule's association iterate with `for_each` over the three VMs.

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

`terraform destroy` works too, with the same variables as the deployment and, on the emulator, the `ARM_METADATA_HOSTNAME` and `ARM_SUBSCRIPTION_ID` that `deploy.sh` exports (see `providers.tf`); `cleanup.sh` also removes the SSH key pair.
