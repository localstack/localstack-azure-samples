# Virtual Machines with Private Link: an Application Gateway or a Load Balancer in front of two web VMs

This sample publishes a web application that runs on two Linux virtual machines to a consumer's virtual network through [Azure Private Link](https://learn.microsoft.com/en-us/azure/private-link/private-link-overview), with no peering between the two networks and no traffic over the Internet. It follows the FastTrack for Azure article [Configure Azure Application Gateway Private Link](https://techcommunity.microsoft.com/blog/fasttrackforazureblog/configure-azure-application-gateway-private-link/3799926) and comes in two variants, picked with the `FRONTEND_TYPE` variable:

- `ApplicationGateway` (the default): an [Azure Application Gateway](https://learn.microsoft.com/en-us/azure/application-gateway/overview) (WAF_v2) with a [Web Application Firewall policy](https://learn.microsoft.com/en-us/azure/web-application-firewall/ag/policy-overview) in front of the VMs, published through its [private link configuration](https://learn.microsoft.com/en-us/azure/application-gateway/private-link).
- `LoadBalancer`: a Standard [internal load balancer](https://learn.microsoft.com/en-us/azure/load-balancer/load-balancer-overview) in front of the same VMs, published through a [Private Link service](https://learn.microsoft.com/en-us/azure/private-link/private-link-service-overview).

The consumer reaches the application from a client VM, which it reaches in turn through [Azure Bastion](https://learn.microsoft.com/en-us/azure/bastion/bastion-overview). The same scripts, Bicep template and Terraform configuration deploy to real Azure and to the LocalStack for Azure emulator.

## Architecture

The solution is composed of the following Azure resources:

1. [Azure Resource Group](https://learn.microsoft.com/en-us/azure/azure-resource-manager/management/manage-resource-groups-cli): A logical container scoping all resources in this sample.
2. The provider's [virtual network](https://learn.microsoft.com/en-us/azure/virtual-network/virtual-networks-overview) (`10.21.0.0/16`) with three subnets:
   - `BackendSubnet` (`10.21.1.0/24`): the two web VMs and, in the `LoadBalancer` variant, the load balancer's frontend. A [network security group](https://learn.microsoft.com/en-us/azure/virtual-network/network-security-groups-overview) lets HTTP in from the virtual network, and a [NAT gateway](https://learn.microsoft.com/en-us/azure/nat-gateway/nat-overview) with a Standard static public IP address carries the VMs' outbound traffic, since they have no public IP address of their own.
   - `AppGatewaySubnet` (`10.21.0.0/24`, `ApplicationGateway` variant only): the Application Gateway's own subnet.
   - `PrivateLinkSubnet` (`10.21.2.0/24`): the NAT addresses of the private link configuration or of the Private Link service. Its [private link service network policies are disabled](https://learn.microsoft.com/en-us/azure/private-link/disable-private-link-service-network-policy), as both require, and Microsoft Learn asks for a subnet [dedicated to the private link configuration](https://learn.microsoft.com/en-us/azure/application-gateway/private-link-configure#subnet-considerations-for-private-link-configuration).
3. Two web [virtual machines](https://learn.microsoft.com/en-us/azure/virtual-machines/linux/overview) (Ubuntu 24.04, `Standard_B1s`, no public IP address). At their first boot, [cloud-init](https://learn.microsoft.com/en-us/azure/virtual-machines/linux/using-cloud-init) runs the [`src/cloud-init.yaml`](./src/cloud-init.yaml) custom data: it installs nginx and Node.js, runs a small Node.js app on `127.0.0.1:3000` that answers every request with the VM's host name, and makes nginx its reverse proxy on port 80.
4. The frontend of the variant:
   - `ApplicationGateway`: a WAF_v2 Application Gateway with a WAF policy in prevention mode (Microsoft default rule set 2.1). Its backend pool lists the private IP addresses of the two VMs, an HTTP health probe checks them, and its private link configuration hangs on the gateway's frontend IP configuration (`appGatewayFrontendIP`). A v2 gateway outside a network-isolated deployment needs a public frontend; the listener on it serves the private endpoint too.
   - `LoadBalancer`: a Standard internal load balancer whose frontend takes a private address of the backend subnet, with an HTTP health probe, a rule for TCP port 80, and the VMs' network interfaces in its backend pool. A Private Link service sits on its frontend.
5. The consumer's virtual network (`10.22.0.0/16`), not peered with the provider's:
   - `DefaultSubnet` (`10.22.0.0/24`): the client VM and a [private endpoint](https://learn.microsoft.com/en-us/azure/private-link/private-endpoint-overview) to the Application Gateway (group id `appGatewayFrontendIP`) or to the Private Link service. The deploying identity can approve connections to the gateway or the Private Link service, so the connection is approved at once.
   - `AzureBastionSubnet` (`10.22.1.0/26`): Azure Bastion (Standard, with native client support), which opens SSH sessions to the client VM.
6. A [private DNS zone](https://learn.microsoft.com/en-us/azure/dns/private-dns-overview) `<prefix>.internal`, linked to the consumer's network, whose `app` A record holds the private endpoint's address. Azure creates no DNS record for a private endpoint to an Application Gateway or a Private Link service, so the deployment writes it.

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
    end

    subgraph provider["Provider virtual network 10.21.0.0/16"]
        direction TB
        front["ApplicationGateway: WAF_v2 + private link configuration<br/>or<br/>LoadBalancer: Standard internal LB + Private Link service"]
        subgraph backend["BackendSubnet, NSG"]
            vm1["Web VM 1<br/>nginx + Node.js"]
            vm2["Web VM 2<br/>nginx + Node.js"]
        end
        nat["NAT gateway<br/>Standard static public IP"]
    end

    internet((Internet))

    operator -->|"az network bastion ssh"| bastion
    bastion -->|"SSH"| client
    client -. "resolves app.&lt;prefix&gt;.internal" .-> dns
    client -->|"HTTP to the private endpoint's address"| pe
    pe ==>|"Private Link"| front
    front --> vm1
    front --> vm2
    backend -->|"outbound: apt packages"| nat
    nat --> internet

    style consumer fill:#ffffff,stroke:#999999,color:#333333
    style provider fill:#ffffff,stroke:#999999,color:#333333
    style backend fill:#ffffff,stroke:#bbbbbb,color:#333333
```

The life of a request: an operator opens an SSH session to the client VM through Azure Bastion → on the client VM, `app.<prefix>.internal` resolves through the private DNS zone to the private endpoint's address → the request goes through Private Link to the Application Gateway's listener or to the load balancer's rule → it is forwarded to one of the two web VMs, where nginx hands it to the Node.js app → the app answers with its host name, so repeated calls show both VMs.

## Prerequisites

- [Docker](https://docs.docker.com/get-docker/)
- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli), with the `bastion` and `ssh` extensions (`scripts/deploy.sh` and `scripts/validate.sh` install `bastion`, and `scripts/call-app.sh` installs both, when they are missing)
- An OpenSSH client with `ssh-keygen`
- [lstk CLI](https://docs.localstack.cloud/aws/developer-tools/running-localstack/lstk/)
- [Terraform](https://developer.hashicorp.com/terraform/downloads) (for the Terraform deployment)
- [Bicep](https://learn.microsoft.com/en-us/azure/azure-resource-manager/bicep/install) (for the Bicep deployment)
- A LocalStack account with a valid `LOCALSTACK_AUTH_TOKEN` (see the [Auth Token guide](https://docs.localstack.cloud/getting-started/auth-token/))

## Setup

Start the LocalStack Azure emulator and route the Azure CLI to it:

```bash
export LOCALSTACK_AUTH_TOKEN=<your_auth_token>
lstk start --type azure
lstk az start-interception
az login --service-principal -u any-app -p any-pass --tenant any-tenant
```

To deploy to real Azure instead, stop the interception (`lstk az stop-interception`), sign in with `az login`, and pick a `PREFIX` of your own so the resource group name does not clash with an existing one.

## Deployment

Every deployment method reads the same variables: `PREFIX` and `SUFFIX` (default `local` and `test`) build the resource names, `FRONTEND_TYPE` picks the variant (`ApplicationGateway` or `LoadBalancer`), `LOCATION` the region (default `westeurope`) and `VM_SIZE` the size of the three VMs (default `Standard_B1s`). The two variants share resource names, so give each its own `PREFIX` (and with it its own resource group). With the same `PREFIX`, the Azure CLI scripts and Bicep do not turn an existing deployment of one variant into the other, and Terraform replaces it (see `terraform/README.md`). Each method generates an SSH key pair for the VMs' admin user in the sample's `keys` folder, which git ignores, unless one already exists for the same `PREFIX` and `SUFFIX`.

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

## Testing

```bash
bash scripts/validate.sh
bash scripts/call-app.sh
```

Set the same `PREFIX`, `SUFFIX` and `FRONTEND_TYPE` as the deployment. `validate.sh` checks the resources, whichever method deployed them, and exits non-zero on any mismatch:

1. The backend subnet sends its outbound traffic through the NAT gateway, whose public IP address is Standard and static, and carries the network security group; the private link subnet has its private link service network policies disabled.
2. The two virtual networks are not peered.
3. The three VMs are running and have no public IP address.
4. `ApplicationGateway`: the gateway is WAF_v2, provisioned and running, uses the WAF policy in prevention mode, has one private link configuration and lists two backend addresses. `LoadBalancer`: the load balancer is Standard, its frontend sits in the backend subnet, its backend pool holds the two network interfaces and its probe is HTTP; the Private Link service is provisioned.
5. The private endpoint sits in the consumer's network, targets the gateway or the Private Link service, and its connection is approved.
6. The private DNS zone is linked to the consumer's network, and its `app` record holds the private endpoint's address.
7. Azure Bastion is Standard, with tunneling enabled.

`call-app.sh` calls the application the way a consumer does. It opens an SSH session to the client VM through Azure Bastion (`az network bastion ssh` with the generated private key), resolves `app.<prefix>.internal` there and calls it ten times with `curl`. It retries up to 40 times, 15 seconds apart, until the name resolves to the private endpoint's address and both web VMs have answered: the VMs install their packages at the first boot, and the health probe needs a round to find them healthy.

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
getent hosts app.local.internal
curl http://app.local.internal/
```

## Cleanup

```bash
bash scripts/cleanup.sh
```

The script deletes the resource group, waits until it is gone, and removes the SSH key pair; `NO_WAIT=1` only starts the deletion. On Azure, the Application Gateway, Azure Bastion and the NAT gateway are billed by the hour, so delete the resource group as soon as you are done.

## LocalStack notes

- **Virtual machines** run as Docker containers started from an Ubuntu 24.04 image with systemd, sshd and cloud-init, which the emulator builds the first time a VM needs it. cloud-init runs the custom data as on Azure, and the packages come from the Ubuntu archive.
- **Traffic** follows the virtual networks: a VM's traffic goes through its subnet's routes and network security groups, a private endpoint delivers a connection to the Application Gateway's listener or to the load balancer's rule behind the Private Link service, and the gateway's and the load balancer's health probes decide which VM gets each request. A web VM sees the connections come from the emulator's address, where on Azure they come from an Application Gateway instance or from the Private Link service's NAT address.
- **Outbound traffic** of the web VMs leaves from the emulator's host address rather than from the NAT gateway's public IP address.
- **Azure Bastion** opens real SSH sessions to the client VM, so `az network bastion ssh` works as on Azure.
- **DNS**: the client VM resolves the private DNS zone through LocalStack's DNS server, which must be running (it is by default).

## References

- [Configure Azure Application Gateway Private Link](https://techcommunity.microsoft.com/blog/fasttrackforazureblog/configure-azure-application-gateway-private-link/3799926) (FastTrack for Azure blog)
- [Application Gateway Private Link](https://learn.microsoft.com/en-us/azure/application-gateway/private-link) and [Configure Application Gateway Private Link](https://learn.microsoft.com/en-us/azure/application-gateway/private-link-configure)
- [What is Azure Private Link service?](https://learn.microsoft.com/en-us/azure/private-link/private-link-service-overview)
- [Disable network policies for Private Link service source IP](https://learn.microsoft.com/en-us/azure/private-link/disable-private-link-service-network-policy)
- [Azure NAT Gateway](https://learn.microsoft.com/en-us/azure/nat-gateway/nat-overview)
- [Connect to a VM using Bastion and the native client](https://learn.microsoft.com/en-us/azure/bastion/connect-vm-native-client-linux)
- [LocalStack for Azure](https://docs.localstack.cloud/azure/)
