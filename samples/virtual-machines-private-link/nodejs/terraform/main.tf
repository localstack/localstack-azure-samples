locals {
  is_application_gateway       = var.frontend_type == "ApplicationGateway"
  resource_group_name          = "${var.prefix}-rg"
  web_vm_names                 = ["${var.prefix}-web-vm-1-${var.suffix}", "${var.prefix}-web-vm-2-${var.suffix}"]
  client_vm_name               = "${var.prefix}-client-vm-${var.suffix}"
  private_dns_zone_name        = "${var.prefix}.internal"
  private_dns_record_name      = "app"
  load_balancer_frontend_name  = "frontend"
  app_gateway_frontend_ip_name = "appGatewayFrontendIP"
  app_gateway_frontend_port    = "appGatewayFrontendPort"
  app_gateway_backend_pool     = "appGatewayBackendPool"
  app_gateway_http_settings    = "appGatewayBackendHttpSettings"
  app_gateway_http_listener    = "appGatewayHttpListener"
  app_gateway_probe            = "http-probe"
  app_gateway_private_link     = "private-link"
  # The data sources of the data collection rule (Syslog and performance counters), shared with the Azure CLI scripts and
  # Bicep
  data_sources = jsondecode(file("${path.module}/../src/monitoring/data-sources.json"))
  # The VMs the Azure Monitor Agent runs on, by name
  monitored_vm_ids = merge(
    { for index, name in local.web_vm_names : name => azurerm_linux_virtual_machine.web[index].id },
    { (local.client_vm_name) = azurerm_linux_virtual_machine.client.id },
  )
  vm_image = {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }
}

resource "azurerm_resource_group" "example" {
  name     = local.resource_group_name
  location = var.location
  tags     = var.tags
}

# The NAT gateway of the backend subnet, with a Standard static public IP address: the web VMs have no public IP
# address, and their outbound traffic (cloud-init's package installation) leaves through it
resource "azurerm_public_ip" "nat_gateway" {
  name                = "${var.prefix}-nat-gateway-pip-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  sku                 = "Standard"
  allocation_method   = "Static"
  tags                = var.tags
}

resource "azurerm_nat_gateway" "example" {
  name                    = "${var.prefix}-nat-gateway-${var.suffix}"
  location                = azurerm_resource_group.example.location
  resource_group_name     = azurerm_resource_group.example.name
  sku_name                = "Standard"
  idle_timeout_in_minutes = 4
  tags                    = var.tags
}

resource "azurerm_nat_gateway_public_ip_association" "example" {
  nat_gateway_id       = azurerm_nat_gateway.example.id
  public_ip_address_id = azurerm_public_ip.nat_gateway.id
}

# Lets HTTP in from the virtual network: the Application Gateway subnet and the private link NAT addresses. The load
# balancer's health probes come from 168.63.129.16 and are let in by the default AllowAzureLoadBalancerInBound rule.
resource "azurerm_network_security_group" "backend" {
  name                = "${var.prefix}-backend-nsg-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  tags                = var.tags

  security_rule {
    name                       = "AllowHttpFromVirtualNetwork"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = "VirtualNetwork"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_range     = tostring(var.http_port)
  }
}

# The provider's network: the web VMs (and the load balancer's frontend) in the backend subnet, the Application
# Gateway's own subnet, and the subnet of the private link NAT addresses, whose private link service network policies
# are disabled, as a private link configuration and a private link service require
resource "azurerm_virtual_network" "server" {
  name                = "${var.prefix}-server-vnet-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  address_space       = ["10.21.0.0/16"]
  tags                = var.tags
}

resource "azurerm_subnet" "backend" {
  name                 = "BackendSubnet"
  resource_group_name  = azurerm_resource_group.example.name
  virtual_network_name = azurerm_virtual_network.server.name
  address_prefixes     = ["10.21.1.0/24"]
}

resource "azurerm_subnet_network_security_group_association" "backend" {
  subnet_id                 = azurerm_subnet.backend.id
  network_security_group_id = azurerm_network_security_group.backend.id
}

resource "azurerm_subnet_nat_gateway_association" "backend" {
  subnet_id      = azurerm_subnet.backend.id
  nat_gateway_id = azurerm_nat_gateway.example.id
}

# The NAT gateway of the consumer's default subnet: the client VM has no other way out, and its Azure Monitor Agent needs
# one to reach Azure Monitor. A NAT gateway serves the subnets of a single virtual network, so each network has its own.
resource "azurerm_public_ip" "client_nat_gateway" {
  name                = "${var.prefix}-client-nat-gateway-pip-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  sku                 = "Standard"
  allocation_method   = "Static"
  tags                = var.tags
}

resource "azurerm_nat_gateway" "client" {
  name                    = "${var.prefix}-client-nat-gateway-${var.suffix}"
  location                = azurerm_resource_group.example.location
  resource_group_name     = azurerm_resource_group.example.name
  sku_name                = "Standard"
  idle_timeout_in_minutes = 4
  tags                    = var.tags
}

resource "azurerm_nat_gateway_public_ip_association" "client" {
  nat_gateway_id       = azurerm_nat_gateway.client.id
  public_ip_address_id = azurerm_public_ip.client_nat_gateway.id
}

resource "azurerm_subnet" "private_link" {
  name                                          = "PrivateLinkSubnet"
  resource_group_name                           = azurerm_resource_group.example.name
  virtual_network_name                          = azurerm_virtual_network.server.name
  address_prefixes                              = ["10.21.2.0/24"]
  private_link_service_network_policies_enabled = false
}

resource "azurerm_subnet" "app_gateway" {
  count                = local.is_application_gateway ? 1 : 0
  name                 = "AppGatewaySubnet"
  resource_group_name  = azurerm_resource_group.example.name
  virtual_network_name = azurerm_virtual_network.server.name
  address_prefixes     = ["10.21.0.0/24"]
}

# The consumer's network, not peered with the provider's: the client VM and the private endpoint share its default
# subnet, and Azure Bastion has its own
resource "azurerm_virtual_network" "client" {
  name                = "${var.prefix}-client-vnet-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  address_space       = ["10.22.0.0/16"]
  tags                = var.tags
}

resource "azurerm_subnet" "client" {
  name                 = "DefaultSubnet"
  resource_group_name  = azurerm_resource_group.example.name
  virtual_network_name = azurerm_virtual_network.client.name
  address_prefixes     = ["10.22.0.0/24"]
}

resource "azurerm_subnet_nat_gateway_association" "client" {
  subnet_id      = azurerm_subnet.client.id
  nat_gateway_id = azurerm_nat_gateway.client.id
}

resource "azurerm_subnet" "bastion" {
  name                 = "AzureBastionSubnet"
  resource_group_name  = azurerm_resource_group.example.name
  virtual_network_name = azurerm_virtual_network.client.name
  address_prefixes     = ["10.22.1.0/26"]
}

# The Log Analytics workspace that receives the VMs' Syslog events, performance counters and heartbeats, billed by the
# GB ingested
resource "azurerm_log_analytics_workspace" "example" {
  name                = "${var.prefix}-log-analytics-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = var.tags
}

# The user-assigned managed identity of the Azure Monitor Agent. Every VM gets it, and the agent's settings name it, so
# the agent signs in with it to fetch the data collection rules associated with its VM and to send their data. It needs
# no role assignment: the association of a rule with the VM is what lets the agent use the rule.
resource "azurerm_user_assigned_identity" "monitor_agent" {
  name                = "${var.prefix}-monitor-agent-identity-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  tags                = var.tags
}

# The data collection rule for Linux: the Syslog events and performance counters of src/monitoring/data-sources.json
# flow to the workspace as the Microsoft-Syslog and Microsoft-Perf streams
resource "azurerm_monitor_data_collection_rule" "example" {
  name                = "${var.prefix}-vm-dcr-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  kind                = "Linux"
  description         = "Syslog events and performance counters of the sample's Linux VMs"
  tags                = var.tags

  destinations {
    log_analytics {
      name                  = "workspace"
      workspace_resource_id = azurerm_log_analytics_workspace.example.id
    }
  }

  data_flow {
    streams      = ["Microsoft-Syslog", "Microsoft-Perf"]
    destinations = ["workspace"]
  }

  data_sources {
    dynamic "syslog" {
      for_each = local.data_sources.syslog
      content {
        name           = syslog.value.name
        streams        = syslog.value.streams
        facility_names = syslog.value.facilityNames
        log_levels     = syslog.value.logLevels
      }
    }

    dynamic "performance_counter" {
      for_each = local.data_sources.performanceCounters
      content {
        name                          = performance_counter.value.name
        streams                       = performance_counter.value.streams
        sampling_frequency_in_seconds = performance_counter.value.samplingFrequencyInSeconds
        counter_specifiers            = performance_counter.value.counterSpecifiers
      }
    }
  }
}

# The two web VMs, without a public IP address. Their custom data is the cloud-init file that installs nginx and the
# Node.js app; the NAT gateway association comes first, so the packages can be downloaded at the first boot.
resource "azurerm_network_interface" "web" {
  count               = length(local.web_vm_names)
  name                = "${local.web_vm_names[count.index]}-nic"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  tags                = var.tags

  ip_configuration {
    name                          = "ipconfig1"
    subnet_id                     = azurerm_subnet.backend.id
    private_ip_address_allocation = "Dynamic"
  }
}

resource "azurerm_linux_virtual_machine" "web" {
  count                 = length(local.web_vm_names)
  name                  = local.web_vm_names[count.index]
  computer_name         = local.web_vm_names[count.index]
  location              = azurerm_resource_group.example.location
  resource_group_name   = azurerm_resource_group.example.name
  size                  = var.vm_size
  admin_username        = var.admin_username
  network_interface_ids = [azurerm_network_interface.web[count.index].id]
  custom_data           = filebase64("${path.module}/../src/server/cloud-init.yaml")
  tags                  = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.monitor_agent.id]
  }

  admin_ssh_key {
    username   = var.admin_username
    public_key = var.ssh_public_key
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }

  source_image_reference {
    publisher = local.vm_image.publisher
    offer     = local.vm_image.offer
    sku       = local.vm_image.sku
    version   = local.vm_image.version
  }

  depends_on = [
    azurerm_subnet_nat_gateway_association.backend,
    azurerm_subnet_network_security_group_association.backend,
    azurerm_nat_gateway_public_ip_association.example,
  ]
}

# The Custom Script Extension (version 2) on each web VM, for demonstration only: cloud-init already configures them. Its
# protected settings, shared with the Azure CLI scripts and Bicep, hold a command that writes a marker file and prints
# its line, which the extension's instance view reports (scripts/validate.sh checks it).
resource "azurerm_virtual_machine_extension" "custom_script" {
  count                      = length(local.web_vm_names)
  name                       = "custom-script"
  virtual_machine_id         = azurerm_linux_virtual_machine.web[count.index].id
  publisher                  = "Microsoft.Azure.Extensions"
  type                       = "CustomScript"
  type_handler_version       = "2.1"
  auto_upgrade_minor_version = true
  protected_settings         = file("${path.module}/../src/server/custom-script-settings.json")
  tags                       = var.tags
}

# The client VM in the consumer's network, reached only through Azure Bastion. Its custom data makes sure the DNS tools
# (dig, nslookup and host) are installed.
resource "azurerm_network_interface" "client" {
  name                = "${local.client_vm_name}-nic"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  tags                = var.tags

  ip_configuration {
    name                          = "ipconfig1"
    subnet_id                     = azurerm_subnet.client.id
    private_ip_address_allocation = "Dynamic"
  }
}

resource "azurerm_linux_virtual_machine" "client" {
  name                  = local.client_vm_name
  computer_name         = local.client_vm_name
  location              = azurerm_resource_group.example.location
  resource_group_name   = azurerm_resource_group.example.name
  size                  = var.vm_size
  admin_username        = var.admin_username
  network_interface_ids = [azurerm_network_interface.client.id]
  custom_data           = filebase64("${path.module}/../src/client/cloud-init.yaml")
  tags                  = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.monitor_agent.id]
  }

  admin_ssh_key {
    username   = var.admin_username
    public_key = var.ssh_public_key
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }

  source_image_reference {
    publisher = local.vm_image.publisher
    offer     = local.vm_image.offer
    sku       = local.vm_image.sku
    version   = local.vm_image.version
  }

  depends_on = [
    azurerm_subnet_nat_gateway_association.client,
    azurerm_nat_gateway_public_ip_association.client,
  ]
}

# The association of the data collection rule with each VM, which tells the VM's Azure Monitor Agent what to collect and
# where to send it
resource "azurerm_monitor_data_collection_rule_association" "example" {
  for_each                = local.monitored_vm_ids
  name                    = "${azurerm_monitor_data_collection_rule.example.name}-association"
  target_resource_id      = each.value
  data_collection_rule_id = azurerm_monitor_data_collection_rule.example.id
  description             = "Sends the VM's Syslog events and performance counters to the Log Analytics workspace"
}

# The Azure Monitor Agent on each VM. It signs in with the user-assigned managed identity its settings name (by resource
# id) and sends what the data collection rules associated with the VM ask for. With automatic minor version upgrades,
# Azure installs the newest 1.x version the region offers, and automatic upgrades keep it current. On the web VMs it
# waits for the Custom Script Extension, so a VM handles one extension operation at a time.
resource "azurerm_virtual_machine_extension" "monitor_agent" {
  for_each                   = local.monitored_vm_ids
  name                       = "AzureMonitorLinuxAgent"
  virtual_machine_id         = each.value
  publisher                  = "Microsoft.Azure.Monitor"
  type                       = "AzureMonitorLinuxAgent"
  type_handler_version       = "1.0"
  auto_upgrade_minor_version = true
  automatic_upgrade_enabled  = true
  tags                       = var.tags
  settings = jsonencode({
    authentication = {
      managedIdentity = {
        "identifier-name"  = "mi_res_id"
        "identifier-value" = azurerm_user_assigned_identity.monitor_agent.id
      }
    }
  })

  depends_on = [azurerm_virtual_machine_extension.custom_script]
}

# Application Gateway variant: a WAF_v2 gateway with a WAF policy in prevention mode, whose backend pool lists the web
# VMs' private IP addresses. A v2 gateway outside a network-isolated deployment needs a public frontend IP configuration;
# its private link configuration hangs on that frontend, so the listener on it also serves the private endpoints of the
# consumer's network.
resource "azurerm_web_application_firewall_policy" "example" {
  count               = local.is_application_gateway ? 1 : 0
  name                = "${var.prefix}-waf-policy-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  tags                = var.tags

  policy_settings {
    enabled            = true
    mode               = "Prevention"
    request_body_check = true
  }

  managed_rules {
    managed_rule_set {
      type    = "Microsoft_DefaultRuleSet"
      version = "2.1"
    }
  }
}

resource "azurerm_public_ip" "app_gateway" {
  count               = local.is_application_gateway ? 1 : 0
  name                = "${var.prefix}-app-gateway-pip-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  sku                 = "Standard"
  allocation_method   = "Static"
  tags                = var.tags
}

resource "azurerm_application_gateway" "example" {
  count               = local.is_application_gateway ? 1 : 0
  name                = "${var.prefix}-app-gateway-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  firewall_policy_id  = azurerm_web_application_firewall_policy.example[0].id
  tags                = var.tags

  sku {
    name     = "WAF_v2"
    tier     = "WAF_v2"
    capacity = 1
  }

  gateway_ip_configuration {
    name      = "appGatewayFrontendIPConfiguration"
    subnet_id = azurerm_subnet.app_gateway[0].id
  }

  frontend_ip_configuration {
    name                            = local.app_gateway_frontend_ip_name
    public_ip_address_id            = azurerm_public_ip.app_gateway[0].id
    private_link_configuration_name = local.app_gateway_private_link
  }

  frontend_port {
    name = local.app_gateway_frontend_port
    port = var.http_port
  }

  backend_address_pool {
    name         = local.app_gateway_backend_pool
    ip_addresses = azurerm_network_interface.web[*].private_ip_address
  }

  probe {
    name                                      = local.app_gateway_probe
    protocol                                  = "Http"
    host                                      = "127.0.0.1"
    path                                      = "/"
    interval                                  = 15
    timeout                                   = 15
    unhealthy_threshold                       = 3
    pick_host_name_from_backend_http_settings = false
  }

  backend_http_settings {
    name                  = local.app_gateway_http_settings
    cookie_based_affinity = "Disabled"
    port                  = var.http_port
    protocol              = "Http"
    request_timeout       = 30
    probe_name            = local.app_gateway_probe
  }

  http_listener {
    name                           = local.app_gateway_http_listener
    frontend_ip_configuration_name = local.app_gateway_frontend_ip_name
    frontend_port_name             = local.app_gateway_frontend_port
    protocol                       = "Http"
  }

  request_routing_rule {
    name                       = "rule1"
    rule_type                  = "Basic"
    priority                   = 100
    http_listener_name         = local.app_gateway_http_listener
    backend_address_pool_name  = local.app_gateway_backend_pool
    backend_http_settings_name = local.app_gateway_http_settings
  }

  private_link_configuration {
    name = local.app_gateway_private_link

    ip_configuration {
      name                          = "private-link-ip-configuration"
      subnet_id                     = azurerm_subnet.private_link.id
      private_ip_address_allocation = "Dynamic"
      primary                       = true
    }
  }
}

# Load balancer variant: a Standard internal load balancer whose frontend takes a private address of the backend
# subnet, an HTTP probe on nginx, a rule for TCP port 80, and a private link service on the frontend
resource "azurerm_lb" "example" {
  count               = local.is_application_gateway ? 0 : 1
  name                = "${var.prefix}-ilb-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  sku                 = "Standard"
  tags                = var.tags

  frontend_ip_configuration {
    name                          = local.load_balancer_frontend_name
    subnet_id                     = azurerm_subnet.backend.id
    private_ip_address_allocation = "Dynamic"
  }
}

resource "azurerm_lb_backend_address_pool" "example" {
  count           = local.is_application_gateway ? 0 : 1
  name            = "web-pool"
  loadbalancer_id = azurerm_lb.example[0].id
}

resource "azurerm_lb_probe" "example" {
  count               = local.is_application_gateway ? 0 : 1
  name                = "http-probe"
  loadbalancer_id     = azurerm_lb.example[0].id
  protocol            = "Http"
  port                = var.http_port
  request_path        = "/"
  interval_in_seconds = 5
  number_of_probes    = 1
  probe_threshold     = 1
}

resource "azurerm_lb_rule" "example" {
  count                          = local.is_application_gateway ? 0 : 1
  name                           = "http"
  loadbalancer_id                = azurerm_lb.example[0].id
  protocol                       = "Tcp"
  frontend_port                  = var.http_port
  backend_port                   = var.http_port
  frontend_ip_configuration_name = local.load_balancer_frontend_name
  backend_address_pool_ids       = [azurerm_lb_backend_address_pool.example[0].id]
  probe_id                       = azurerm_lb_probe.example[0].id
  idle_timeout_in_minutes        = 4
}

resource "azurerm_network_interface_backend_address_pool_association" "web" {
  count                   = local.is_application_gateway ? 0 : length(local.web_vm_names)
  network_interface_id    = azurerm_network_interface.web[count.index].id
  ip_configuration_name   = azurerm_network_interface.web[count.index].ip_configuration[0].name
  backend_address_pool_id = azurerm_lb_backend_address_pool.example[0].id
}

resource "azurerm_private_link_service" "example" {
  count                                       = local.is_application_gateway ? 0 : 1
  name                                        = "${var.prefix}-pls-${var.suffix}"
  location                                    = azurerm_resource_group.example.location
  resource_group_name                         = azurerm_resource_group.example.name
  load_balancer_frontend_ip_configuration_ids = [azurerm_lb.example[0].frontend_ip_configuration[0].id]
  tags                                        = var.tags

  nat_ip_configuration {
    name                       = "nat-ip-configuration"
    subnet_id                  = azurerm_subnet.private_link.id
    private_ip_address_version = "IPv4"
    primary                    = true
  }
}

# The private endpoint in the consumer's network: to the Application Gateway, naming its frontend IP configuration as
# the subresource, or to the private link service. Whoever applies this can approve connections to the target, so it is
# approved at once.
resource "azurerm_private_endpoint" "example" {
  name                = "${var.prefix}-private-endpoint-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  subnet_id           = azurerm_subnet.client.id
  tags                = var.tags

  private_service_connection {
    name                           = "${var.prefix}-private-endpoint-connection-${var.suffix}"
    private_connection_resource_id = local.is_application_gateway ? azurerm_application_gateway.example[0].id : azurerm_private_link_service.example[0].id
    subresource_names              = local.is_application_gateway ? [local.app_gateway_frontend_ip_name] : null
    is_manual_connection           = false
  }
}

# A private DNS zone linked to the consumer's network. Azure creates no record for a private endpoint to an Application
# Gateway or a private link service, so the A record is written here from the endpoint's address.
resource "azurerm_private_dns_zone" "example" {
  name                = local.private_dns_zone_name
  resource_group_name = azurerm_resource_group.example.name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "client" {
  name                 = "link-to-${azurerm_virtual_network.client.name}"
  private_dns_zone_id  = azurerm_private_dns_zone.example.id
  virtual_network_id   = azurerm_virtual_network.client.id
  registration_enabled = false
  tags                 = var.tags
}

resource "azurerm_private_dns_a_record" "app" {
  name                = local.private_dns_record_name
  private_dns_zone_id = azurerm_private_dns_zone.example.id
  ttl                 = 3600
  records             = [azurerm_private_endpoint.example.private_service_connection[0].private_ip_address]
  tags                = var.tags
}

# Azure Bastion in the consumer's network. The Standard SKU with tunneling enabled lets the Azure CLI open an SSH
# session to the client VM (az network bastion ssh).
resource "azurerm_public_ip" "bastion" {
  name                = "${var.prefix}-bastion-pip-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  sku                 = "Standard"
  allocation_method   = "Static"
  tags                = var.tags
}

resource "azurerm_bastion_host" "example" {
  name                = "${var.prefix}-bastion-${var.suffix}"
  location            = azurerm_resource_group.example.location
  resource_group_name = azurerm_resource_group.example.name
  sku                 = "Standard"
  tunneling_enabled   = true
  tags                = var.tags

  ip_configuration {
    name                 = "bastion-ip-configuration"
    subnet_id            = azurerm_subnet.bastion.id
    public_ip_address_id = azurerm_public_ip.bastion.id
  }
}
