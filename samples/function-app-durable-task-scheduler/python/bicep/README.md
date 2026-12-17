# Bicep deployment

[`main.bicep`](./main.bicep) declares the storage account, the Durable Task Scheduler and its task hub (`Microsoft.DurableTask/schedulers@2025-11-01`), the App Service plan, the function app with its system-assigned managed identity and app settings, and the Durable Task Data Contributor role assignment on the scheduler. [`deploy.sh`](./deploy.sh) creates the resource group, validates and deploys the template, then deploys the code. The deploy scripts zip `function_app.py`, `host.json` and `requirements.txt` and deploy them with a remote build, which installs `azure-functions` and `azure-functions-durable`.

The template's outputs give the scheduler's endpoint and the task hub's dashboard URL.
