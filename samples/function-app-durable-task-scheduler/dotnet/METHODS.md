# Durable Functions Methods Documentation

This document describes the functions of the order fulfillment app, implemented in [`src/OrderFulfillment/OrderFunctions.cs`](./src/OrderFulfillment/OrderFunctions.cs). Every orchestration, activity and entity runs on the Durable Task Scheduler.

## HTTP functions

| Function | Route | Description |
| -------- | ----- | ----------- |
| `submit_order` | `POST /api/orders` | Starts `process_order` for the order in the body, as the instance `order-<orderId>`, and answers with the instance's management links (202). A body without an `orderId` or items is refused (400). |
| `get_order` | `GET /api/orders/{instanceId}` | Answers the instance's `runtimeStatus`, `customStatus` and `output`, or 404 for an unknown instance. |
| `approve_order` | `POST /api/orders/{instanceId}/approve` | Raises the `Approval` event on the instance, with the body as its data (202). |
| `get_inventory` | `GET /api/inventory/{product}` | Answers the stock the product's `inventory` entity holds, 0 for a product never stocked. |
| `restock` | `POST /api/inventory/{product}` | Signals the product's `inventory` entity to add the quantity in the body (202). |

An order looks like this:

```json
{"orderId": "o-42", "items": [{"product": "monitor", "quantity": 2, "price": 200}, {"product": "keyboard", "quantity": 3, "price": 40}]}
```

## Orchestration

**`process_order`** reserves every line with `reserve_item` in parallel (fan-out/fan-in), signals each product's `inventory` entity to remove the reserved quantity, and computes the total. When the total exceeds 100 it sets its custom status to `awaiting-approval` and waits for the `Approval` event, raced against a five-minute durable timer: the timer winning ends the orchestration with the status `rejected`. It then calls `charge_payment` and returns the order's id, status, total and receipt. Its custom status follows the stages `reserving`, `awaiting-approval` and `charging`.

## Activities

| Activity | Input | Output |
| -------- | ----- | ------ |
| `reserve_item` | An order line | The reserved line |
| `charge_payment` | The order's id and total | A receipt, `receipt-<orderId>` |

## Entity

**`inventory`** holds the stock of one product, keyed by the product's name. `add` and `remove` change it by their input, and `get` returns it.
