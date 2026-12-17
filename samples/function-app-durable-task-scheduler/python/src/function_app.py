"""Order fulfillment with Durable Functions on a Durable Task Scheduler.

POST /api/orders starts the process_order orchestration for an order. The orchestration reserves every line of the
order in parallel (fan-out/fan-in), removes the reserved quantities from the inventory entity of each product, waits
for a manager's approval when the order total exceeds APPROVAL_THRESHOLD (an external event raced against a timer),
and then charges the payment. The orchestrations, activities and entities run on the Durable Task Scheduler named by
the DURABLE_TASK_SCHEDULER_CONNECTION_STRING app setting (host.json selects the azureManaged storage provider).
"""

import json
import logging
from datetime import timedelta

import azure.durable_functions as df
import azure.functions as func

app = df.DFApp(http_auth_level=func.AuthLevel.ANONYMOUS)

# Orders above this total wait for a manager's approval
APPROVAL_THRESHOLD = 100
# How long an order waits for its approval before it is rejected
APPROVAL_TIMEOUT = timedelta(minutes=5)


@app.route(route="orders", methods=["POST"])
@app.durable_client_input(client_name="client")
async def submit_order(req: func.HttpRequest, client: df.DurableOrchestrationClient) -> func.HttpResponse:
    """Start the fulfillment of the order in the request body and answer with its management links."""
    try:
        order = req.get_json()
    except ValueError:
        return func.HttpResponse("The request body must be a JSON order", status_code=400)
    if not isinstance(order, dict) or not order.get("orderId") or not order.get("items"):
        return func.HttpResponse("An order needs an orderId and at least one item", status_code=400)
    instance_id = await client.start_new("process_order", f"order-{order['orderId']}", order)
    logging.info("Started the fulfillment of order %s as instance %s", order["orderId"], instance_id)
    return client.create_check_status_response(req, instance_id)


@app.route(route="orders/{instanceId}", methods=["GET"])
@app.durable_client_input(client_name="client")
async def get_order(req: func.HttpRequest, client: df.DurableOrchestrationClient) -> func.HttpResponse:
    """The status of an order's fulfillment."""
    status = await client.get_status(req.route_params["instanceId"])
    if status is None or status.instance_id is None:
        return func.HttpResponse("No such order", status_code=404)
    runtime_status = status.runtime_status
    document = {
        "instanceId": status.instance_id,
        "runtimeStatus": getattr(runtime_status, "value", runtime_status),
        "customStatus": status.custom_status,
        "output": status.output,
    }
    return func.HttpResponse(json.dumps(document), mimetype="application/json")


@app.route(route="orders/{instanceId}/approve", methods=["POST"])
@app.durable_client_input(client_name="client")
async def approve_order(req: func.HttpRequest, client: df.DurableOrchestrationClient) -> func.HttpResponse:
    """Approve an order that waits for its approval."""
    try:
        approval = req.get_json()
    except ValueError:
        approval = {}
    await client.raise_event(req.route_params["instanceId"], "Approval", approval or {"approvedBy": "manager"})
    return func.HttpResponse(status_code=202)


@app.route(route="inventory/{product}", methods=["GET"])
@app.durable_client_input(client_name="client")
async def get_inventory(req: func.HttpRequest, client: df.DurableOrchestrationClient) -> func.HttpResponse:
    """The stock of a product, as its inventory entity holds it."""
    state = await client.read_entity_state(df.EntityId("inventory", req.route_params["product"]))
    stock = state.entity_state if state.entity_exists else 0
    return func.HttpResponse(json.dumps({"product": req.route_params["product"], "stock": stock}), mimetype="application/json")


@app.route(route="inventory/{product}", methods=["POST"])
@app.durable_client_input(client_name="client")
async def restock(req: func.HttpRequest, client: df.DurableOrchestrationClient) -> func.HttpResponse:
    """Add the quantity in the request body to the stock of a product."""
    try:
        quantity = int(req.get_json())
    except (ValueError, TypeError):
        return func.HttpResponse("The request body must be a quantity", status_code=400)
    await client.signal_entity(df.EntityId("inventory", req.route_params["product"]), "add", quantity)
    return func.HttpResponse(status_code=202)


@app.orchestration_trigger(context_name="context")
def process_order(context: df.DurableOrchestrationContext):
    order = context.get_input()
    context.set_custom_status({"stage": "reserving"})
    lines = yield context.task_all([context.call_activity("reserve_item", line) for line in order["items"]])
    total = sum(line["price"] * line["quantity"] for line in lines)
    for line in lines:
        context.signal_entity(df.EntityId("inventory", line["product"]), "remove", line["quantity"])

    if total > APPROVAL_THRESHOLD:
        context.set_custom_status({"stage": "awaiting-approval", "total": total})
        approval = context.wait_for_external_event("Approval")
        timeout = context.create_timer(context.current_utc_datetime + APPROVAL_TIMEOUT)
        winner = yield context.task_any([approval, timeout])
        if winner == timeout:
            return {"orderId": order["orderId"], "status": "rejected", "reason": "approval timed out", "total": total}
        timeout.cancel()

    context.set_custom_status({"stage": "charging", "total": total})
    receipt = yield context.call_activity("charge_payment", {"orderId": order["orderId"], "total": total})
    return {"orderId": order["orderId"], "status": "completed", "total": total, "receipt": receipt}


@app.activity_trigger(input_name="line")
def reserve_item(line: dict) -> dict:
    logging.info("Reserved %s x %s", line["quantity"], line["product"])
    return {"product": line["product"], "quantity": line["quantity"], "price": line["price"]}


@app.activity_trigger(input_name="payment")
def charge_payment(payment: dict) -> str:
    logging.info("Charged %s for order %s", payment["total"], payment["orderId"])
    return f"receipt-{payment['orderId']}"


@app.entity_trigger(context_name="context")
def inventory(context: df.DurableEntityContext):
    """The stock of one product: add and remove change it, get reads it."""
    stock = context.get_state(lambda: 0)
    operation = context.operation_name
    if operation == "add":
        stock += context.get_input()
    elif operation == "remove":
        stock -= context.get_input()
    elif operation == "get":
        context.set_result(stock)
    context.set_state(stock)
