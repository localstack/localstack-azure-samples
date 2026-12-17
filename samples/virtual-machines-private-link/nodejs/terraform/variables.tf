variable "prefix" {
  description = "The prefix of every resource name."
  type        = string
  default     = "local"
}

variable "suffix" {
  description = "The suffix of every resource name."
  type        = string
  default     = "test"
}

variable "location" {
  description = "The Azure region of the resources."
  type        = string
  default     = "westeurope"
}

variable "frontend_type" {
  description = "What sits in front of the two web VMs: ApplicationGateway (WAF_v2 with a private link configuration) or LoadBalancer (a Standard internal load balancer with a private link service)."
  type        = string
  default     = "ApplicationGateway"

  validation {
    condition     = contains(["ApplicationGateway", "LoadBalancer"], var.frontend_type)
    error_message = "frontend_type must be ApplicationGateway or LoadBalancer."
  }
}

variable "vm_size" {
  description = "The size of the three VMs."
  type        = string
  default     = "Standard_B1s"
}

variable "admin_username" {
  description = "The name of the VMs' admin user."
  type        = string
  default     = "azureuser"
}

variable "ssh_public_key" {
  description = "The SSH public key of the VMs' admin user."
  type        = string
}

variable "http_port" {
  description = "The port the web VMs, the Application Gateway and the load balancer serve HTTP on."
  type        = number
  default     = 80
}

variable "tags" {
  description = "The tags of every resource."
  type        = map(string)
  default = {
    environment = "test"
    iac         = "terraform"
  }
}
