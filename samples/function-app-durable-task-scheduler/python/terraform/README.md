# Terraform deployment

The azurerm provider has no Durable Task Scheduler resource, so [`main.tf`](./main.tf) declares the scheduler and its task hub with the [azapi provider](https://registry.terraform.io/providers/Azure/azapi/latest/docs) (`Microsoft.DurableTask/schedulers@2025-11-01`), and everything else with azurerm: the resource group, the storage account, the App Service plan, the function app with its system-assigned managed identity and app settings, and the Durable Task Data Contributor role assignment.

[`deploy.sh`](./deploy.sh) points both providers at the target the Azure CLI uses (the emulator after `lstk az start-interception`, Azure otherwise), applies the configuration, then deploys the code. The deploy scripts zip `function_app.py`, `host.json` and `requirements.txt` and deploy them with a remote build, which installs `azure-functions` and `azure-functions-durable`.

The outputs give the scheduler's endpoint and the task hub's dashboard URL.
