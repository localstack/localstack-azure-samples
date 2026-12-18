terraform {
  required_version = ">=1.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "=5.1.0"
    }
    # The azurerm provider has no Durable Task Scheduler resource: the scheduler and its task hub are azapi resources
    azapi = {
      source  = "Azure/azapi"
      version = "=2.14.0"
    }
  }
}

provider "azurerm" {
  features {
    resource_group {
      prevent_deletion_if_contains_resources = false
    }
  }

  # Dual-target, deliberately: nothing emulator-specific is hardcoded here. deploy.sh exports ARM_SUBSCRIPTION_ID and
  # ARM_TENANT_ID on both targets and, only when the active az cloud is LocalStack, the emulator's endpoints. Both
  # providers authenticate with the Azure CLI session.
}

provider "azapi" {}
