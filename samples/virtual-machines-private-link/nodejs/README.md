# Virtual Machines with Private Link: an Application Gateway or a Load Balancer in front of two web VMs

This sample publishes a web application that runs on two Linux virtual machines to a consumer's virtual network through [Azure Private Link](https://learn.microsoft.com/en-us/azure/private-link/private-link-overview), with no peering between the two networks and no traffic over the Internet. It follows the FastTrack for Azure article [Configure Azure Application Gateway Private Link](https://techcommunity.microsoft.com/blog/fasttrackforazureblog/configure-azure-application-gateway-private-link/3799926) and comes in two variants, picked with the `FRONTEND_TYPE` variable:

- `ApplicationGateway` (the default): an [Azure Application Gateway](https://learn.microsoft.com/en-us/azure/application-gateway/overview) (WAF_v2) with a [Web Application Firewall policy](https://learn.microsoft.com/en-us/azure/web-application-firewall/ag/policy-overview) in front of the VMs, published through its [private link configuration](https://learn.microsoft.com/en-us/azure/application-gateway/private-link).
- `LoadBalancer`: a Standard [internal load balancer](https://learn.microsoft.com/en-us/azure/load-balancer/load-balancer-overview) in front of the same VMs, published through a [Private Link service](https://learn.microsoft.com/en-us/azure/private-link/private-link-service-overview).

The consumer reaches the application from a client VM, which it reaches in turn through [Azure Bastion](https://learn.microsoft.com/en-us/azure/bastion/bastion-overview). The [Azure Monitor Agent](https://learn.microsoft.com/en-us/azure/azure-monitor/agents/azure-monitor-agent-overview) on the three VMs sends their Syslog events, performance counters and heartbeats to a [Log Analytics workspace](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/log-analytics-workspace-overview), where you query them with KQL. The same scripts, Bicep template and Terraform configuration deploy to real Azure and to the LocalStack for Azure emulator.

## Architecture

The solution is composed of the following Azure resources:

1. [Azure Resource Group](https://learn.microsoft.com/en-us/azure/azure-resource-manager/management/manage-resource-groups-cli): A logical container scoping all resources in this sample.
2. The provider's [virtual network](https://learn.microsoft.com/en-us/azure/virtual-network/virtual-networks-overview) (`10.21.0.0/16`) with three subnets:
   - `BackendSubnet` (`10.21.1.0/24`): the two web VMs and, in the `LoadBalancer` variant, the load balancer's frontend. A [network security group](https://learn.microsoft.com/en-us/azure/virtual-network/network-security-groups-overview) lets HTTP in from the virtual network, and a [NAT gateway](https://learn.microsoft.com/en-us/azure/nat-gateway/nat-overview) with a Standard static public IP address carries the VMs' outbound traffic, since they have no public IP address of their own.
   - `AppGatewaySubnet` (`10.21.0.0/24`, `ApplicationGateway` variant only): the Application Gateway's own subnet.
   - `PrivateLinkSubnet` (`10.21.2.0/24`): the NAT addresses of the private link configuration or of the Private Link service. Its [private link service network policies are disabled](https://learn.microsoft.com/en-us/azure/private-link/disable-private-link-service-network-policy), as both require, and Microsoft Learn asks for a subnet [dedicated to the private link configuration](https://learn.microsoft.com/en-us/azure/application-gateway/private-link-configure#subnet-considerations-for-private-link-configuration).
3. Two web [virtual machines](https://learn.microsoft.com/en-us/azure/virtual-machines/linux/overview) (Ubuntu 24.04, `Standard_B1s`, no public IP address). At their first boot, [cloud-init](https://learn.microsoft.com/en-us/azure/virtual-machines/linux/using-cloud-init) runs the [`src/server/cloud-init.yaml`](./src/server/cloud-init.yaml) custom data: it installs nginx, Node.js and the DNS tools of `bind9-dnsutils` (`dig`, `nslookup` and `host`), runs a small Node.js app on `127.0.0.1:3000` that answers every request with the VM's host name, and makes nginx its reverse proxy on port 80. Each web VM also carries the [Custom Script Extension](https://learn.microsoft.com/en-us/azure/virtual-machines/extensions/custom-script-linux), for demonstration only (see [Custom Script Extension](#custom-script-extension)). Like the client VM, both have the Azure Monitor Agent and its managed identity (see [Monitoring](#monitoring)).
4. The frontend of the variant:
   - `ApplicationGateway`: a WAF_v2 Application Gateway with a WAF policy in prevention mode (Microsoft default rule set 2.1). Its backend pool lists the private IP addresses of the two VMs, an HTTP health probe checks them, and its private link configuration hangs on the gateway's frontend IP configuration (`appGatewayFrontendIP`). A v2 gateway outside a network-isolated deployment needs a public frontend; the listener on it serves the private endpoint too.
   - `LoadBalancer`: a Standard internal load balancer whose frontend takes a private address of the backend subnet, with an HTTP health probe, a rule for TCP port 80, and the VMs' network interfaces in its backend pool. A Private Link service sits on its frontend.
5. The consumer's virtual network (`10.22.0.0/16`), not peered with the provider's:
   - `DefaultSubnet` (`10.22.0.0/24`): the client VM, whose [`src/client/cloud-init.yaml`](./src/client/cloud-init.yaml) custom data makes sure `dig`, `nslookup` and `host` are installed (Azure's Ubuntu image already has them), and a [private endpoint](https://learn.microsoft.com/en-us/azure/private-link/private-endpoint-overview) to the Application Gateway (group id `appGatewayFrontendIP`) or to the Private Link service. The deploying identity can approve connections to the gateway or the Private Link service, so the connection is approved at once. A NAT gateway of its own, with a Standard static public IP address, carries the client VM's outbound traffic, which the Azure Monitor Agent needs to reach Azure Monitor: the client VM has no public IP address, and a NAT gateway serves the subnets of one virtual network only.
   - `AzureBastionSubnet` (`10.22.1.0/26`): Azure Bastion (Standard, with native client support), which opens SSH sessions to the client VM.
6. A [private DNS zone](https://learn.microsoft.com/en-us/azure/dns/private-dns-overview) `<prefix>.internal`, linked to the consumer's network, whose `app` A record holds the private endpoint's address. Azure creates no DNS record for a private endpoint to an Application Gateway or a Private Link service, so the deployment writes it.
7. Monitoring (see [Monitoring](#monitoring)):
   - A [Log Analytics workspace](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/log-analytics-workspace-overview) (pay-as-you-go `PerGB2018` pricing tier, 30 days of retention), which receives the VMs' data.
   - A [user-assigned managed identity](https://learn.microsoft.com/en-us/entra/identity/managed-identities-azure-resources/overview), assigned to the three VMs, which the Azure Monitor Agent signs in with.
   - A [data collection rule](https://learn.microsoft.com/en-us/azure/azure-monitor/data-collection/data-collection-rule-overview) for Linux, which collects Syslog events and performance counters and sends them to the workspace, and one [association](https://learn.microsoft.com/en-us/azure/azure-monitor/data-collection/data-collection-rule-associations) of it with each VM.
   - The [Azure Monitor Agent](https://learn.microsoft.com/en-us/azure/azure-monitor/agents/azure-monitor-agent-overview) VM extension (`AzureMonitorLinuxAgent`) on each VM.

```mermaid
%%{init: {"flowchart": {"nodeSpacing": 40, "rankSpacing": 60}}}%%
flowchart LR
    operator((Operator))

    subgraph consumer["Consumer virtual network 10.22.0.0/16 (not peered)"]
        direction TB
        bastion["Azure Bastion<br/>Standard, tunneling"]
        client["Client VM"]
        pe["Private endpoint"]
        dns[("Private DNS zone<br/>app.&lt;prefix&gt;.internal")]
        clientnat["NAT gateway<br/>Standard static public IP"]
    end

    subgraph provider["Provider virtual network 10.21.0.0/16"]
        direction TB
        front["ApplicationGateway: WAF_v2 + private link configuration<br/>or<br/>LoadBalancer: Standard internal LB + Private Link service"]
        subgraph backend["BackendSubnet, NSG"]
            vm1["Web VM 1<br/>nginx + Node.js"]
            vm2["Web VM 2<br/>nginx + Node.js"]
            cse[["Custom Script Extension 2.1<br/>demo only"]]
        end
        nat["NAT gateway<br/>Standard static public IP"]
    end

    subgraph monitoring["Monitoring"]
        direction TB
        ama[["Azure Monitor Agent<br/>AzureMonitorLinuxAgent extension<br/>on each of the three VMs"]]
        identity["User-assigned<br/>managed identity"]
        dcr["Data collection rule (Linux)<br/>Syslog + performance counters,<br/>associated with each VM"]
        law[("Log Analytics workspace<br/>PerGB2018")]
    end

    internet((Internet))

    operator -->|"az network bastion ssh<br/>or the portal's Bastion page"| bastion
    bastion -->|"SSH"| client
    client -. "resolves app.&lt;prefix&gt;.internal" .-> dns
    client -->|"HTTP to the private endpoint's address"| pe
    pe ==>|"Private Link"| front
    front --> vm1
    front --> vm2
    cse -. "runs on each web VM:<br/>writes /var/www/cse-demo.txt" .-> vm1
    cse -.-> vm2
    backend -->|"outbound"| nat
    client -->|"outbound"| clientnat
    nat --> internet
    clientnat --> internet
    ama -. "runs on" .-> client
    ama -. "runs on" .-> backend
    identity -. "assigned to the VMs;<br/>the agent signs in with it" .-> ama
    dcr -. "tells the agent<br/>what to collect" .-> ama
    ama ==>|"Syslog, Perf, Heartbeat<br/>through the NAT gateways"| law

    style consumer fill:#ffffff,stroke:#999999,color:#333333
    style provider fill:#ffffff,stroke:#999999,color:#333333
    style backend fill:#ffffff,stroke:#bbbbbb,color:#333333
    style monitoring fill:#ffffff,stroke:#999999,color:#333333
    style cse fill:#f5f5f5,stroke:#999999,stroke-dasharray: 4 3,color:#333333
```

The life of a request: an operator opens an SSH session to the client VM through Azure Bastion → on the client VM, `app.<prefix>.internal` resolves through the private DNS zone to the private endpoint's address → the request goes through Private Link to the Application Gateway's listener or to the load balancer's rule → it is forwarded to one of the two web VMs, where nginx hands it to the Node.js app → the app answers with its host name, so repeated calls show both VMs.

## Prerequisites

- [Docker](https://docs.docker.com/get-docker/)
- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli), with the `bastion`, `ssh`, `monitor-control-service` and `log-analytics` extensions. The scripts install the ones they use when they are missing: `scripts/deploy.sh` and `scripts/validate.sh` install `bastion` and `monitor-control-service`, `scripts/call-app.sh` installs `bastion` and `ssh`, and `scripts/query-logs-and-metrics.sh` installs `log-analytics`.
- An OpenSSH client with `ssh-keygen`
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/)
- [Terraform](https://developer.hashicorp.com/terraform/downloads) (for the Terraform deployment)
- [Bicep](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/install) (for the Bicep deployment)
- A LocalStack account with a valid `LOCALSTACK_AUTH_TOKEN` (see the [Auth Token guide](https://docs.localstack.cloud/getting-started/auth-token/))
- The `localstack/localstack-azure:dev` image: the emulator's Azure Monitor Agent support, which the monitoring part of this sample needs, is not in a numbered LocalStack release yet

## Setup

Start the LocalStack Azure emulator and route the Azure CLI to it:

```bash
export LOCALSTACK_AUTH_TOKEN=<your_auth_token>
lstk start --type azure --image localstack/localstack-azure:dev
lstk az start-interception
az login --service-principal -u any-app -p any-pass --tenant any-tenant
```

To deploy to real Azure instead, stop the interception (`lstk az stop-interception`), sign in with `az login`, and pick a `PREFIX` of your own so the resource group name does not clash with an existing one.

## Deployment

Every deployment method reads the same variables: `PREFIX` and `SUFFIX` (default `local` and `test`) build the resource names, `FRONTEND_TYPE` picks the variant (`ApplicationGateway` or `LoadBalancer`), `LOCATION` the region (default `westeurope`) and `VM_SIZE` the size of the three VMs (default `Standard_B1s`). The two variants share resource names, so give each its own `PREFIX` (and with it its own resource group). With the same `PREFIX`, the Azure CLI scripts and Bicep do not turn an existing deployment of one variant into the other, and Terraform replaces it (see `terraform/README.md`). Each method generates an SSH key pair for the VMs' admin user in the sample's `keys` folder, which git ignores, unless one already exists for the same `PREFIX` and `SUFFIX` (see [Virtual machine credentials](#virtual-machine-credentials)). A VM's custom data can't change once the VM exists ([Microsoft Learn](https://learn.microsoft.com/en-us/azure/virtual-machines/custom-data#can-i-update-custom-data-after-the-vm-has-been-created)), so remove a deployment made with an older version of this sample, whose client VM has no custom data, with `scripts/cleanup.sh` before you deploy again.

### Azure CLI scripts

```bash
bash scripts/deploy.sh
FRONTEND_TYPE=LoadBalancer PREFIX=locallb bash scripts/deploy.sh
```

The script creates the resources one by one with the Azure CLI and skips those that already exist, so it is safe to run twice. It reads the private endpoint's address from its network interface and writes it into the private DNS zone.

### Terraform

```bash
cd terraform
bash deploy.sh
```

The Terraform configuration declares the same resources, with the variant picked by the `frontend_type` variable. See [terraform/README.md](./terraform/README.md).

### Bicep

```bash
cd bicep
bash deploy.sh
```

The Bicep template deploys the same resources through the modules in [bicep/modules](./bicep/modules), with the variant picked by the `frontendType` parameter. See [bicep/README.md](./bicep/README.md).

## Virtual machine credentials

The three VMs share one admin user, `azureuser`, who signs in with an SSH key alone: every provisioning method gives the VMs a public key, sets no password and disables password authentication.

| Method | Admin user name | SSH key and password authentication |
|---|---|---|
| Azure CLI scripts | `ADMIN_USERNAME='azureuser'` in [`scripts/deploy.sh`](./scripts/deploy.sh) | `az vm create --admin-username "$ADMIN_USERNAME" --ssh-key-values <public key file>`. With a public key and no password, the Azure CLI uses its Linux default, `--authentication-type ssh`, which disables password authentication. |
| Bicep | `param adminUsername string = 'azureuser'` in [`bicep/main.bicep`](./bicep/main.bicep) | `bicep/deploy.sh` exports the public key as `SSH_PUBLIC_KEY`, `main.bicepparam` reads it into `sshPublicKey`, and [`bicep/modules/virtual-machine.bicep`](./bicep/modules/virtual-machine.bicep) sets `disablePasswordAuthentication: true` and writes the key to `/home/azureuser/.ssh/authorized_keys`. |
| Terraform | `variable "admin_username"` (default `azureuser`) in [`terraform/variables.tf`](./terraform/variables.tf), which `terraform/deploy.sh` sets with `-var "admin_username=$ADMIN_USERNAME"` from its own `ADMIN_USERNAME='azureuser'` | `terraform/deploy.sh` passes the public key as `-var "ssh_public_key=..."`, and each `azurerm_linux_virtual_machine` in [`terraform/main.tf`](./terraform/main.tf) puts it in an `admin_ssh_key` block and sets no `admin_password`, so `disable_password_authentication` keeps its default, `true`. |

- **Method**: the way the sample is deployed.
- **Admin user name**: where the method defines the user name.
- **SSH key and password authentication**: how the public key reaches the VMs and what turns password authentication off.

`scripts/validate.sh` checks the result on each VM: the admin user is `azureuser` and `disablePasswordAuthentication` is `true`.

### The SSH key pair

Each deploy script (`scripts/deploy.sh`, `bicep/deploy.sh` and `terraform/deploy.sh`) makes the key pair before it creates any VM, with:

```bash
ssh-keygen -q -t ed25519 -N "" -C azureuser -f keys/<PREFIX>-<SUFFIX>-id_ed25519
```

- The key is an Ed25519 key without a passphrase, with the comment `azureuser`. The private key is `keys/<PREFIX>-<SUFFIX>-id_ed25519` and the public key is the same name with `.pub`; with the defaults, `keys/local-test-id_ed25519`.
- When the private key file already exists, the script reuses the pair. The three methods build the same file name from `PREFIX` and `SUFFIX`, so they share one pair, and a rerun keeps the key the VMs already trust.
- Only the public key goes into the VMs' configuration, as their authorized key. The private key stays in the `keys` folder, which the sample's `.gitignore` keeps out of git, and you hand it over only when you open a session: to your SSH client with `az network bastion ssh`, or to Azure Bastion on the portal's **Bastion** page.
- `scripts/cleanup.sh` deletes both files after it deletes the resource group.

### Which user and key to use

Every SSH session uses the same user and the same private key. Only the client VM can be reached, through Azure Bastion; the web VMs sit in the provider's network, which the Bastion host cannot see.

| Connection | User | Private key |
|---|---|---|
| `scripts/call-app.sh` | `azureuser`, built in | `keys/<PREFIX>-<SUFFIX>-id_ed25519`, found from `PREFIX` and `SUFFIX` |
| `az network bastion ssh` (see [Calling the application by hand](#calling-the-application-by-hand)) | `--username azureuser` | `--ssh-key keys/<PREFIX>-<SUFFIX>-id_ed25519` |
| Azure Portal, **Connect** > **Bastion** (see [Connecting from the Azure Portal](#connecting-from-the-azure-portal)) | **Username**: `azureuser` | **Local File**: `keys/<PREFIX>-<SUFFIX>-id_ed25519` |

- **Connection**: the tool or page that opens the SSH session to the client VM.
- **User**: what to give as the user name.
- **Private key**: the file to give as the key; always the file without `.pub`.

## Custom Script Extension

The two web VMs carry the [Custom Script Extension for Linux](https://learn.microsoft.com/en-us/azure/virtual-machines/extensions/custom-script-linux), version 2, only to show how the extension works. The sample does not need it: cloud-init already configures the VMs at their first boot.

Every method gives each web VM the same extension, named `custom-script`:

| Property | Value |
|---|---|
| `publisher` | `Microsoft.Azure.Extensions` |
| `type` | `CustomScript` |
| `typeHandlerVersion` | `2.1`, with automatic minor version upgrades |
| `protectedSettings` | the content of [`src/server/custom-script-settings.json`](./src/server/custom-script-settings.json) |

- **Property**: the property of the `Microsoft.Compute/virtualMachines/extensions` resource.
- **Value**: what the sample sets it to.

`scripts/deploy.sh` sets it with `az vm extension set --name CustomScript --extension-instance-name custom-script --publisher Microsoft.Azure.Extensions --version 2.1 --protected-settings src/server/custom-script-settings.json`.
In Bicep, [`bicep/modules/virtual-machine.bicep`](./bicep/modules/virtual-machine.bicep) declares a `Microsoft.Compute/virtualMachines/extensions` resource, and `bicep/main.bicep` passes it the file's content with `loadJsonContent`.
In Terraform, an `azurerm_virtual_machine_extension` in [`terraform/main.tf`](./terraform/main.tf) reads the file with `file`.

The file holds one setting, `commandToExecute`, a command that writes a marker file and prints its line:

```bash
mkdir -p /var/www && echo "Custom Script Extension ran on $(hostname) at $(date -u +%FT%TZ)" | tee /var/www/cse-demo.txt
```

Microsoft Learn recommends protected settings, which are encrypted with a key known only to Azure and the VM, so the command goes there; the extension rejects a configuration that sets it in both the public and the protected settings.
The extension runs the command once, as root, and its instance view reports the end of the command's standard output and standard error.
`scripts/validate.sh` checks, on each web VM, that the extension succeeded and that its output names the VM. To read the output yourself:

```bash
az vm extension show \
  --name custom-script \
  --vm-name local-web-vm-1-test \
  --resource-group local-rg \
  --instance-view \
  --query "instanceView.statuses[0].message" \
  --output tsv
```

```text
Enable succeeded:
[stdout]
Custom Script Extension ran on local-web-vm-1-test at 2026-12-16T18:13:15Z

[stderr]
```

On a second run, the Azure CLI scripts leave an extension that already succeeded alone, and remove and set again one in any other state. To make the extension run the command again, give it a new value of its optional `timestamp` setting, which exists for that purpose.

## Monitoring

The [Azure Monitor Agent](https://learn.microsoft.com/en-us/azure/azure-monitor/agents/azure-monitor-agent-overview) runs on the three VMs and sends their Syslog events, performance counters and heartbeats to a Log Analytics workspace. A [data collection rule](https://learn.microsoft.com/en-us/azure/azure-monitor/data-collection/data-collection-rule-overview) tells the agent what to collect and where to send it, and an association links the rule to each VM. Every method deploys the same resources:

| Resource | Name | Settings |
|---|---|---|
| Log Analytics workspace | `<PREFIX>-log-analytics-<SUFFIX>` | Pricing tier `PerGB2018` (pay-as-you-go), 30 days of retention |
| User-assigned managed identity | `<PREFIX>-monitor-agent-identity-<SUFFIX>` | Assigned to the three VMs, no role assignment |
| Data collection rule | `<PREFIX>-vm-dcr-<SUFFIX>` | Kind `Linux`, the data sources of [`src/monitoring/data-sources.json`](./src/monitoring/data-sources.json), one data flow of the `Microsoft-Syslog` and `Microsoft-Perf` streams to the workspace |
| Data collection rule association | `<PREFIX>-vm-dcr-<SUFFIX>-association`, on each VM | Links the rule to the VM |
| VM extension | `AzureMonitorLinuxAgent`, on each VM | Publisher `Microsoft.Azure.Monitor`, type `AzureMonitorLinuxAgent`, version `1.0` with automatic minor version upgrades and automatic upgrades, settings that name the managed identity |

- **Resource**: the kind of Azure resource.
- **Name**: its name, built from `PREFIX` and `SUFFIX` like every other name in the sample.
- **Settings**: what the sample configures on it.

### The data collection rule

The three methods read the rule's data sources from one file, [`src/monitoring/data-sources.json`](./src/monitoring/data-sources.json):

| Data source | Stream | What it collects |
|---|---|---|
| `syslog` | `Microsoft-Syslog` | The facilities `auth`, `authpriv`, `cron`, `daemon`, `kern`, `syslog` and `user`, at the levels `Info` and above (`Info`, `Notice`, `Warning`, `Error`, `Critical`, `Alert`, `Emergency`) |
| `performanceCounters` | `Microsoft-Perf` | Every 60 seconds: `Processor(*)\% Processor Time`, `Memory(*)\Available MBytes Memory`, `Memory(*)\% Used Memory`, `Logical Disk(*)\% Free Space`, `Logical Disk(*)\Free Megabytes`, `Network(*)\Total Bytes Received` and `Network(*)\Total Bytes Transmitted` |

- **Data source**: the name of the data source in the rule.
- **Stream**: the stream the data source produces, and with it the workspace table that receives the records: `Microsoft-Syslog` fills the `Syslog` table, `Microsoft-Perf` the `Perf` table.
- **What it collects**: the Syslog facilities and levels, or the performance counters and their sampling interval. The counter names are the Linux ones listed in [Collect performance counters](https://learn.microsoft.com/en-us/azure/azure-monitor/vm/data-collection-performance); `(*)` takes every instance, such as each CPU and the `total`, or each mount point.

Once a minute the agent also writes a record to the `Heartbeat` table of every workspace its rules send data to; no data source has to ask for it.

The Azure CLI scripts build the rule file from the data sources and pass it to `az monitor data-collection rule create --rule-file`, with `--kind Linux` on the command line, which is where the Azure CLI reads the kind from. The command runs on every deployment, so the rule follows the file. In Bicep, [`bicep/modules/data-collection-rule.bicep`](./bicep/modules/data-collection-rule.bicep) receives the file's content through `loadJsonContent`. In Terraform, `azurerm_monitor_data_collection_rule` in [`terraform/main.tf`](./terraform/main.tf) reads it with `jsondecode(file(...))` and turns each source into a `dynamic` block.

### The Azure Monitor Agent and its identity

The agent signs in with a managed identity to fetch the rules associated with its VM and to send their data, and Microsoft Learn recommends a user-assigned one for easier management at scale ([Azure Monitor Agent requirements](https://learn.microsoft.com/en-us/azure/azure-monitor/agents/azure-monitor-agent-requirements)). The sample gives the three VMs one user-assigned identity and names it in the agent's settings by its resource id (`mi_res_id`), as [Install and manage the Azure Monitor Agent](https://learn.microsoft.com/en-us/azure/azure-monitor/agents/azure-monitor-agent-manage) describes:

```json
{
  "authentication": {
    "managedIdentity": {
      "identifier-name": "mi_res_id",
      "identifier-value": "/subscriptions/<subscription-id>/resourceGroups/<PREFIX>-rg/providers/Microsoft.ManagedIdentity/userAssignedIdentities/<PREFIX>-monitor-agent-identity-<SUFFIX>"
    }
  }
}
```

The identity has no role assignment, and the sample's agents send their data with it on Azure all the same: the association of a rule with a VM is what lets that VM's agent use the rule. The roles on the requirements page, such as Virtual Machine Contributor, are for whoever installs the agent. The extension's version is `1.0`, the form Microsoft Learn's templates use. With automatic minor version upgrades, Azure installs the newest 1.x version the region offers, and automatic upgrades keep it current.

- `scripts/deploy.sh` creates each VM with `az vm create --assign-identity <identity resource id>` (or, for a VM that already exists without it, assigns it with `az vm identity assign`), associates the rule with `az monitor data-collection rule association create`, and installs the agent with `az vm extension set --name AzureMonitorLinuxAgent --publisher Microsoft.Azure.Monitor --version 1.0 --enable-auto-upgrade true --settings <the JSON above>`. On a second run it leaves an association that exists and an agent that succeeded with the same identity alone.
- In Bicep, [`bicep/modules/virtual-machine.bicep`](./bicep/modules/virtual-machine.bicep) gives the VM the identity, declares the agent as a `Microsoft.Compute/virtualMachines/extensions` resource and the association as a `Microsoft.Insights/dataCollectionRuleAssociations` resource scoped to the VM.
- In Terraform, each `azurerm_linux_virtual_machine` has an `identity` block, and `azurerm_virtual_machine_extension.monitor_agent` and `azurerm_monitor_data_collection_rule_association.example` iterate over the three VMs.

On the web VMs, Bicep and Terraform install the agent after the Custom Script Extension, so a VM handles one extension operation at a time.

The agent reaches Azure Monitor over HTTPS, at the endpoints listed in [Azure Monitor Agent network configuration](https://learn.microsoft.com/en-us/azure/azure-monitor/agents/azure-monitor-agent-network-configuration). The VMs have no public IP address, so the NAT gateway of each network carries that traffic: the backend subnet's for the web VMs, the consumer's default subnet's for the client VM.

### Query the monitoring data

```bash
bash scripts/query-logs-and-metrics.sh
```

Set the same `PREFIX` and `SUFFIX` as the deployment. The script writes a demo error event to the syslog of each VM with Run Command (`logger -p user.err -t private-link-demo ...`), so the query of the latest errors has something to show (`SKIP_DEMO_EVENTS=1` skips it), then runs the queries below with `az monitor log-analytics query`, which takes the workspace id (the workspace's `customerId`), and prints each result as a table. On the emulator the records reach the workspace within seconds. On Azure the first ones arrive a few minutes after the agent's installation, and later ones a few minutes after they are written (see [Log data ingestion time in Azure Monitor](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/data-ingestion-time)), so the script retries each query, up to `RETRY_COUNT` times (default 40) every `SLEEP` seconds (default 15), until the records it reads come from all three VMs; for the latest errors, until the demo events of this run have arrived from all three. It exits non-zero when a query still lacks records after the last attempt. The script needs the `log-analytics` Azure CLI extension and installs it when it is missing.

To run a query yourself, read the workspace id and pass it with the query:

```bash
WORKSPACE_ID=$(az monitor log-analytics workspace show \
  --workspace-name local-log-analytics-test \
  --resource-group local-rg \
  --query customerId \
  --output tsv)

az monitor log-analytics query \
  --workspace "$WORKSPACE_ID" \
  --analytics-query 'Heartbeat | summarize arg_max(TimeGenerated, *) by Computer' \
  --output table
```

On Azure, the same queries also run in the Azure portal, on the workspace's **Logs** page. The outputs below come from deployments of the Azure CLI scripts, with the default `PREFIX` (`local`) on the emulator and with `PREFIX=psmonag` on Azure, in `westeurope`; values, times and addresses differ on every run.

#### The latest heartbeat of each VM

```kusto
Heartbeat
| summarize arg_max(TimeGenerated, *) by Computer
| project TimeGenerated, Computer, Category, OSType, OSName, OSMajorVersion, Version, ComputerIP
| order by Computer asc
```

The agent sends a heartbeat once a minute, so a VM whose latest heartbeat is older than a few minutes has stopped reporting. On Azure:

```text
TimeGenerated                 Computer                Category             OSType    OSName    OSMajorVersion    Version    ComputerIP
----------------------------  ----------------------  -------------------  --------  --------  ----------------  ---------  ------------
2026-12-17T09:15:14.1905416Z  psmonag-client-vm-test  Azure Monitor Agent  Linux     Ubuntu    24                1.46.0     20.71.110.11
2026-12-17T09:15:20.0469221Z  psmonag-web-vm-1-test   Azure Monitor Agent  Linux     Ubuntu    24                1.46.0     20.229.20.35
2026-12-17T09:15:11.8184009Z  psmonag-web-vm-2-test   Azure Monitor Agent  Linux     Ubuntu    24                1.46.0     20.229.20.35
```

On the emulator:

```text
TimeGenerated                Computer              Category             OSType    OSName    OSMajorVersion    Version    ComputerIP
---------------------------  --------------------  -------------------  --------  --------  ----------------  ---------  ------------
2026-12-17T09:52:12.74905Z   local-client-vm-test  Azure Monitor Agent  Linux     Ubuntu    24                1.47.0     10.22.0.4
2026-12-17T09:52:02.583868Z  local-web-vm-1-test   Azure Monitor Agent  Linux     Ubuntu    24                1.47.0     10.21.1.4
2026-12-17T09:52:08.357072Z  local-web-vm-2-test   Azure Monitor Agent  Linux     Ubuntu    24                1.47.0     10.21.1.5
```

On Azure, `ComputerIP` is the address the agent's traffic leaves from: the public IP address of the client VM's NAT gateway, and the one of the backend subnet's NAT gateway, shared by the two web VMs. On the emulator it is the VM's private IP address. `Version` is the agent version Azure installed in the region, 1.46.0 in `westeurope` on the day of the run; the emulator reports 1.47.0.

#### Syslog events by VM and severity

```kusto
Syslog
| where TimeGenerated > ago(1h)
| summarize Events = count() by Computer, SeverityLevel
| order by Computer asc, Events desc
```

On Azure:

```text
Computer                SeverityLevel    Events
----------------------  ---------------  --------
psmonag-client-vm-test  info             408
psmonag-client-vm-test  notice           3
psmonag-web-vm-1-test   info             577
psmonag-web-vm-1-test   notice           3
psmonag-web-vm-1-test   error            1
psmonag-web-vm-2-test   info             495
psmonag-web-vm-2-test   notice           3
psmonag-web-vm-2-test   warning          2
```

On the emulator:

```text
Computer              SeverityLevel    Events
--------------------  ---------------  --------
local-client-vm-test  info             5
local-client-vm-test  error            2
local-web-vm-1-test   info             135
local-web-vm-1-test   error            2
local-web-vm-2-test   error            2
```

In the Azure run, only the demo event of `psmonag-web-vm-1-test`, the first one written, had reached the workspace when this query ran; the other two show up in the next query, which the script runs once they are there.

`SeverityLevel` holds the full name of the level (`info`, `notice`, `warning`, `error`, `critical`), not the abbreviation syslog uses (`err`, `crit`). The agent collects what a VM logs after the agent starts, so the counts depend on how long it has run and on what the VM did since: on the emulator, `local-web-vm-1-test` was still running cloud-init when its agent started, and `local-web-vm-2-test` had finished and logged nothing but the demo events. On Azure, most events come from the agent's own `MetricsExtension` process and from the Azure Linux agent (`python3`), with a few from the kernel. The emulator's VMs run neither, and their journal holds no kernel messages, so they report fewer.

#### The latest Syslog errors

```kusto
Syslog
| where SeverityLevel in ("emergency", "alert", "critical", "error")
| top 10 by TimeGenerated desc
| project TimeGenerated, Computer, Facility, SeverityLevel, ProcessName, SyslogMessage
```

The demo events that `query-logs-and-metrics.sh` writes show up here, with the tag they were written with as `ProcessName`. On Azure:

```text
TimeGenerated                Computer                Facility    SeverityLevel    ProcessName        SyslogMessage
---------------------------  ----------------------  ----------  ---------------  -----------------  -------------------------------------------------------------------------------
2026-12-17T09:15:36.105238Z  psmonag-client-vm-test  user        error            private-link-demo  Demo error event written by query-logs-and-metrics.sh on psmonag-client-vm-test
2026-12-17T09:15:03.026033Z  psmonag-web-vm-2-test   user        error            private-link-demo  Demo error event written by query-logs-and-metrics.sh on psmonag-web-vm-2-test
2026-12-17T09:14:30.732031Z  psmonag-web-vm-1-test   user        error            private-link-demo  Demo error event written by query-logs-and-metrics.sh on psmonag-web-vm-1-test
```

On the emulator, after two runs of the script:

```text
TimeGenerated                Computer              Facility    SeverityLevel    ProcessName        SyslogMessage
---------------------------  --------------------  ----------  ---------------  -----------------  -----------------------------------------------------------------------------
2026-12-17T09:52:24.590147Z  local-client-vm-test  user        error            private-link-demo  Demo error event written by query-logs-and-metrics.sh on local-client-vm-test
2026-12-17T09:52:20.253965Z  local-web-vm-2-test   user        error            private-link-demo  Demo error event written by query-logs-and-metrics.sh on local-web-vm-2-test
2026-12-17T09:52:15.986001Z  local-web-vm-1-test   user        error            private-link-demo  Demo error event written by query-logs-and-metrics.sh on local-web-vm-1-test
2026-12-17T09:50:24.609863Z  local-client-vm-test  user        error            private-link-demo  Demo error event written by query-logs-and-metrics.sh on local-client-vm-test
...
```

To write an event yourself, run `logger -p user.err "something failed"` in a session on the client VM (see [Calling the application by hand](#calling-the-application-by-hand)).

#### CPU time per minute of each VM

```kusto
Perf
| where TimeGenerated > ago(5m)
| where ObjectName == "Processor" and CounterName == "% Processor Time" and InstanceName == "total"
| summarize CpuPercent = round(avg(CounterValue), 2) by Computer, bin(TimeGenerated, 1m)
| order by Computer asc, TimeGenerated asc
```

The `total` instance covers every CPU; each CPU has an instance of its own (`cpu0`, and so on). On Azure:

```text
TimeGenerated         Computer                CpuPercent
--------------------  ----------------------  ------------
2026-12-17T09:14:00Z  psmonag-client-vm-test  8.46
2026-12-17T09:15:00Z  psmonag-client-vm-test  7.94
2026-12-17T09:16:00Z  psmonag-client-vm-test  11.7
2026-12-17T09:14:00Z  psmonag-web-vm-1-test   7.56
2026-12-17T09:15:00Z  psmonag-web-vm-1-test   21.22
2026-12-17T09:16:00Z  psmonag-web-vm-1-test   8.53
2026-12-17T09:14:00Z  psmonag-web-vm-2-test   5.72
2026-12-17T09:15:00Z  psmonag-web-vm-2-test   5.39
2026-12-17T09:16:00Z  psmonag-web-vm-2-test   12.81
```

On the emulator:

```text
TimeGenerated         Computer              CpuPercent
--------------------  --------------------  ------------
2026-12-17T09:50:00Z  local-client-vm-test  0.3
2026-12-17T09:51:00Z  local-client-vm-test  0.86
2026-12-17T09:52:00Z  local-client-vm-test  0.53
2026-12-17T09:49:00Z  local-web-vm-1-test   1.94
2026-12-17T09:50:00Z  local-web-vm-1-test   0.4
2026-12-17T09:51:00Z  local-web-vm-1-test   0.71
2026-12-17T09:52:00Z  local-web-vm-1-test   0.76
2026-12-17T09:50:00Z  local-web-vm-2-test   0.39
2026-12-17T09:51:00Z  local-web-vm-2-test   0.65
2026-12-17T09:52:00Z  local-web-vm-2-test   0.66
```

Both targets sample the counters once a minute, on the minute. The emulator shows the CPU time of the VM's container against the cores of the VM size; the Azure VMs also run the agent itself and the Azure Linux agent, so they are busier.

#### The available memory of each VM

```kusto
Perf
| where ObjectName == "Memory" and CounterName == "Available MBytes Memory"
| summarize arg_max(TimeGenerated, CounterValue) by Computer
| project TimeGenerated, Computer, AvailableMBytes = round(CounterValue, 0)
| order by Computer asc
```

On Azure:

```text
TimeGenerated         Computer                AvailableMBytes
--------------------  ----------------------  -----------------
2026-12-17T09:16:00Z  psmonag-client-vm-test  489
2026-12-17T09:16:00Z  psmonag-web-vm-1-test   473
2026-12-17T09:16:00Z  psmonag-web-vm-2-test   471
```

On the emulator:

```text
TimeGenerated         Computer              AvailableMBytes
--------------------  --------------------  -----------------
2026-12-17T09:52:00Z  local-client-vm-test  949
2026-12-17T09:52:00Z  local-web-vm-1-test   921
2026-12-17T09:52:00Z  local-web-vm-2-test   919
```

A `Standard_B1s` VM has 1 GiB of memory. On the emulator the available memory is that size less what the VM's container uses, which leaves out the kernel and the page cache of a real VM.

#### The free space of each VM's root file system

```kusto
Perf
| where ObjectName == "Logical Disk" and CounterName == "% Free Space" and InstanceName == "/"
| summarize arg_max(TimeGenerated, CounterValue) by Computer
| project TimeGenerated, Computer, FreeSpacePercent = round(CounterValue, 1)
| order by Computer asc
```

The `Logical Disk` instances are the mount points, plus `total`. On Azure:

```text
TimeGenerated         Computer                FreeSpacePercent
--------------------  ----------------------  ------------------
2026-12-17T09:16:00Z  psmonag-client-vm-test  89.5
2026-12-17T09:16:00Z  psmonag-web-vm-1-test   88
2026-12-17T09:16:00Z  psmonag-web-vm-2-test   88
```

On the emulator:

```text
TimeGenerated         Computer              FreeSpacePercent
--------------------  --------------------  ------------------
2026-12-17T09:52:00Z  local-client-vm-test  55.8
2026-12-17T09:52:00Z  local-web-vm-1-test   55.8
2026-12-17T09:52:00Z  local-web-vm-2-test   55.8
```

On the emulator the root file system of every VM is the Docker host's, so the three VMs report the same free space, that of the machine the emulator runs on.

## Testing

```bash
bash scripts/validate.sh
bash scripts/call-app.sh
bash scripts/query-logs-and-metrics.sh
```

Set the same `PREFIX`, `SUFFIX` and `FRONTEND_TYPE` as the deployment. `query-logs-and-metrics.sh` reads the monitoring data back from the workspace (see [Query the monitoring data](#query-the-monitoring-data)). `validate.sh` checks the resources, whichever method deployed them, and exits non-zero on any mismatch:

1. The backend subnet sends its outbound traffic through the NAT gateway, whose public IP address is Standard and static, and carries the network security group; the private link subnet has its private link service network policies disabled; the consumer's default subnet sends its outbound traffic through its own NAT gateway.
2. The two virtual networks are not peered.
3. The three VMs are running and have no public IP address, their admin user is `azureuser` and password authentication is disabled.
4. The Custom Script Extension succeeded on each web VM, and the output it reports names that VM.
5. `ApplicationGateway`: the gateway is WAF_v2, provisioned and running, uses the WAF policy in prevention mode, has one private link configuration and lists two backend addresses. `LoadBalancer`: the load balancer is Standard, its frontend sits in the backend subnet, its backend pool holds the two network interfaces and its probe is HTTP; the Private Link service is provisioned.
6. The private endpoint sits in the consumer's network, targets the gateway or the Private Link service, and its connection is approved.
7. The private DNS zone is linked to the consumer's network, and its `app` record holds the private endpoint's address.
8. Azure Bastion is Standard, with tunneling enabled.
9. The Log Analytics workspace is `PerGB2018` and provisioned; the data collection rule is of kind `Linux`, sends the `Microsoft-Perf` and `Microsoft-Syslog` streams and sends them to the workspace; each VM has the agent's managed identity and the rule's association, and its Azure Monitor Agent succeeded and signs in with that identity.

`call-app.sh` calls the application the way a consumer does. It opens an SSH session to the client VM through Azure Bastion (`az network bastion ssh` with the generated private key), resolves `app.<prefix>.internal` there with `dig` and calls it ten times with `curl`. It retries up to 40 times, 15 seconds apart, until the name resolves to the private endpoint's address and both web VMs have answered: the VMs install their packages at the first boot, and the health probe needs a round to find them healthy.

```text
[app.local.internal] resolves to the private endpoint's address [10.22.0.5] on the client VM
Responses:
{"message":"Hello World from host local-web-vm-1-test!","hostname":"local-web-vm-1-test","path":"/","time":"..."}
{"message":"Hello World from host local-web-vm-2-test!","hostname":"local-web-vm-2-test","path":"/","time":"..."}
...
Both web VMs answered through Private Link
```

### Calling the application by hand

On Windows, the OpenSSH client ignores a private key that other users can read, so first restrict the key to your own account, as `call-app.sh` does:

```bash
MSYS2_ARG_CONV_EXCL='*' icacls "$(cygpath -m keys/local-test-id_ed25519)" /inheritance:r /grant:r "$USERDOMAIN\\$USERNAME:F"
```

Open a session to the client VM through Azure Bastion, then call the application from there.
`-4` makes ssh connect to the extension's local tunnel over IPv4, where it listens: Windows resolves `localhost` to `::1` first, and the connection is refused there.

```bash
CLIENT_VM_ID=$(az vm show --name local-client-vm-test --resource-group local-rg --query id --output tsv)
az network bastion ssh \
  --name local-bastion-test \
  --resource-group local-rg \
  --target-resource-id "$CLIENT_VM_ID" \
  --auth-type ssh-key \
  --username azureuser \
  --ssh-key keys/local-test-id_ed25519 \
  -- -4 -o IdentitiesOnly=yes

# On the client VM
dig +short app.local.internal
curl http://app.local.internal/
```

### Connecting from the Azure Portal

The emulator serves a web portal modelled on the Azure portal, and its **Bastion** page opens an SSH session to a VM in a browser tab, as the Azure portal does through Azure Bastion. With the sample deployed with the default `PREFIX` and `SUFFIX`:

1. Open <https://localhost.localstack.cloud:4566/_localstack/portal/> and select **Sign in**. The portal signs you in as a local developer of the emulated tenant; no credentials are involved.
2. Type `Virtual machines` in the search box at the top and select **Virtual machines** under **Services**, or open **All resources** in the left menu. Select `local-client-vm-test`.
3. In the VM's menu, under **Connect**, select **Bastion**. The page reads **Using Bastion: local-bastion-test, SKU Standard**. Fill in the form:

   | Field | Value |
   |---|---|
   | **Username** | `azureuser` |
   | **Authentication Type** | **SSH Private Key from Local File** |
   | **Local File** | `keys/local-test-id_ed25519` in the sample's folder: the private key, not the `.pub` file |
   | **SSH Passphrase** | empty: the key has no passphrase |
   | **Open in new browser tab** | selected (the default) |

   - **Field**: the label on the **Bastion** page.
   - **Value**: what to enter or select.

4. Select **Connect**. A new tab opens with a shell on the client VM, at the `azureuser@local-client-vm-test:~$` prompt.
5. Call the application six times, then look up its name:

   ```bash
   for i in 1 2 3 4 5 6; do curl -s http://app.local.internal; done
   dig +short app.local.internal
   ```

   The requests alternate between the two web VMs, and the name resolves to the private endpoint's address. On the emulator:

   ```text
   {"message":"Hello World from host local-web-vm-2-test!","hostname":"local-web-vm-2-test","path":"/","time":"2026-12-16T18:16:43.218Z"}
   {"message":"Hello World from host local-web-vm-1-test!","hostname":"local-web-vm-1-test","path":"/","time":"2026-12-16T18:16:43.228Z"}
   {"message":"Hello World from host local-web-vm-2-test!","hostname":"local-web-vm-2-test","path":"/","time":"2026-12-16T18:16:43.239Z"}
   {"message":"Hello World from host local-web-vm-1-test!","hostname":"local-web-vm-1-test","path":"/","time":"2026-12-16T18:16:43.249Z"}
   {"message":"Hello World from host local-web-vm-2-test!","hostname":"local-web-vm-2-test","path":"/","time":"2026-12-16T18:16:43.260Z"}
   {"message":"Hello World from host local-web-vm-1-test!","hostname":"local-web-vm-1-test","path":"/","time":"2026-12-16T18:16:43.272Z"}
   10.22.0.5
   ```

   On Azure, in a deployment with `PREFIX=pscseag`, the same commands with `app.pscseag.internal` print:

   ```text
   {"message":"Hello World from host pscseag-web-vm-2-test!","hostname":"pscseag-web-vm-2-test","path":"/","time":"2026-12-16T17:36:11.412Z"}
   {"message":"Hello World from host pscseag-web-vm-1-test!","hostname":"pscseag-web-vm-1-test","path":"/","time":"2026-12-16T17:36:11.437Z"}
   ...
   10.22.0.5
   ```

`nslookup app.local.internal` and `host app.local.internal` give the same address. Every VM has the three tools, which come from the `bind9-dnsutils` package: the web VMs' [`src/server/cloud-init.yaml`](./src/server/cloud-init.yaml) installs it, and the client VM's [`src/client/cloud-init.yaml`](./src/client/cloud-init.yaml) installs it when the image lacks `dig`.

Two details of the form:

- It does not keep the key. After **Connect**, the **Local File** field is empty again, so choose the file again for the next session.
- On Windows, the browser's file picker shows the Windows file system. If you deployed from WSL, the `keys` folder is in the Linux file system, under `\\wsl.localhost\<distribution>\` followed by the sample's path; type that path in the picker's address bar. The key file has no extension, so look for `local-test-id_ed25519` without `.pub`.

On Azure, the same flow runs in the [Azure portal](https://portal.azure.com): open the VM, select **Connect** > **Connect via Bastion**, or **Bastion** in the left menu, and fill in the same fields, as described in [Create an SSH connection to a Linux VM using Azure Bastion](https://learn.microsoft.com/en-us/azure/bastion/bastion-connect-vm-ssh-linux) (the **SSH private key from local file** tab). The names carry your own `PREFIX` and `SUFFIX`.

## Cleanup

```bash
bash scripts/cleanup.sh
```

The script deletes the resource group, waits until it is gone, and removes the SSH key pair; `NO_WAIT=1` only starts the deletion. On Azure, the Application Gateway, Azure Bastion and the two NAT gateways are billed by the hour, so delete the resource group as soon as you are done.

On Azure, deleting the resource group puts the Log Analytics workspace in a [soft-delete state](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/delete-workspace) for 14 days (`az monitor log-analytics workspace list-deleted-workspaces` lists it). A deployment with the same `PREFIX`, `SUFFIX` and region within those 14 days recovers the workspace together with the data it held, so the queries also return the records of the earlier deployment.

## LocalStack notes

- **Virtual machines** run as Docker containers started from an Ubuntu 24.04 image with systemd, sshd and cloud-init, which the emulator builds the first time a VM needs it. cloud-init runs the custom data as on Azure, and the packages come from the Ubuntu archive.
- **Traffic** follows the virtual networks: a VM's traffic goes through its subnet's routes and network security groups, a private endpoint delivers a connection to the Application Gateway's listener or to the load balancer's rule behind the Private Link service, and the gateway's and the load balancer's health probes decide which VM gets each request. A web VM sees the connections come from the emulator's address, where on Azure they come from an Application Gateway instance or from the Private Link service's NAT address.
- **Outbound traffic** of the web VMs leaves from the emulator's host address rather than from the NAT gateway's public IP address.
- **Azure Bastion** opens real SSH sessions to the client VM, so `az network bastion ssh` and the portal's **Bastion** page work as on Azure.
- **The Custom Script Extension** runs `commandToExecute` in the web VM as on Azure, and its instance view reports the command's output in the same format.
- **The VM image** is a minimized Ubuntu 24.04, without the DNS tools Azure's Ubuntu image ships. The client VM's cloud-init installs them, from the Ubuntu archive, only where they are missing.
- **DNS**: the client VM resolves the private DNS zone through LocalStack's DNS server, which must be running (it is by default).
- **The Azure Monitor Agent** extension succeeds as on Azure, but no agent runs inside the VM. While a VM has the extension, an identity the agent can sign in with and an associated data collection rule with a Log Analytics destination, the emulator reads the VM's journal, its container's CPU and memory accounting, `/proc` and file systems, and writes the `Syslog`, `Perf` and `Heartbeat` records the rule asks for to the workspace, within seconds. The records have the same columns as on Azure, with these differences, which [Query the monitoring data](#query-the-monitoring-data) shows: `Heartbeat` reports the VM's private IP address as `ComputerIP` where Azure reports the public IP address its traffic leaves from, and leaves the geolocation columns (`RemoteIPCountry`, `RemoteIPLatitude`, `RemoteIPLongitude`) empty; the journal holds no kernel messages; the memory counters describe the VM size less what the VM's container uses, and the disk counters the Docker host's disk; `Version` is 1.47.0.

## References

- [Configure Azure Application Gateway Private Link](https://techcommunity.microsoft.com/blog/fasttrackforazureblog/configure-azure-application-gateway-private-link/3799926) (FastTrack for Azure blog)
- [Application Gateway Private Link](https://learn.microsoft.com/en-us/azure/application-gateway/private-link) and [Configure Application Gateway Private Link](https://learn.microsoft.com/en-us/azure/application-gateway/private-link-configure)
- [What is Azure Private Link service?](https://learn.microsoft.com/en-us/azure/private-link/private-link-service-overview)
- [Disable network policies for Private Link service source IP](https://learn.microsoft.com/en-us/azure/private-link/disable-private-link-service-network-policy)
- [Azure NAT Gateway](https://learn.microsoft.com/en-us/azure/nat-gateway/nat-overview)
- [Connect to a VM using Bastion and the native client](https://learn.microsoft.com/en-us/azure/bastion/connect-vm-native-client-linux)
- [Create an SSH connection to a Linux VM using Azure Bastion](https://learn.microsoft.com/en-us/azure/bastion/bastion-connect-vm-ssh-linux)
- [Use the Azure Custom Script Extension Version 2 with Linux virtual machines](https://learn.microsoft.com/en-us/azure/virtual-machines/extensions/custom-script-linux)
- [Azure Monitor Agent overview](https://learn.microsoft.com/en-us/azure/azure-monitor/agents/azure-monitor-agent-overview) and [Install and manage the Azure Monitor Agent](https://learn.microsoft.com/en-us/azure/azure-monitor/agents/azure-monitor-agent-manage)
- [Data collection rules in Azure Monitor](https://learn.microsoft.com/en-us/azure/azure-monitor/data-collection/data-collection-rule-overview)
- [Collect Syslog events](https://learn.microsoft.com/en-us/azure/azure-monitor/vm/data-collection-syslog) and [Collect performance counters](https://learn.microsoft.com/en-us/azure/azure-monitor/vm/data-collection-performance) with the Azure Monitor Agent
- The [Syslog](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/tables/syslog), [Perf](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/tables/perf) and [Heartbeat](https://learn.microsoft.com/en-us/azure/azure-monitor/reference/tables/heartbeat) table references
- [LocalStack for Azure](https://docs.localstack.cloud/azure/)
