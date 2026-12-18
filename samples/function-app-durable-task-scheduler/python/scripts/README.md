# Azure CLI deployment

[`deploy.sh`](./deploy.sh) creates every resource with the Azure CLI and deploys the function app:

1. Installs the `durabletask` extension of the Azure CLI.
2. Creates the resource group, the storage account, the Durable Task Scheduler (Consumption SKU) and its `orders` task hub.
3. Creates the App Service plan and the function app with a system-assigned managed identity.
4. Assigns the Durable Task Data Contributor role to the managed identity on the scheduler.
5. Sets `DURABLE_TASK_SCHEDULER_CONNECTION_STRING` (`Endpoint=<scheduler endpoint>;Authentication=ManagedIdentity`) and `TASKHUB_NAME`.
6. Deploys the code. The deploy scripts zip `function_app.py`, `host.json` and `requirements.txt` and deploy them with a remote build, which installs `azure-functions` and `azure-functions-durable`.

[`call-orchestrations.sh`](./call-orchestrations.sh) runs the workflow and [`validate.sh`](./validate.sh) lists what was deployed. Every script reads `PREFIX` and `SUFFIX` (default `local` and `test`).
