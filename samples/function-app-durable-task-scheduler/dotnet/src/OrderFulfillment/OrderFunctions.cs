using System.Net;
using System.Text.Json;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Azure.Functions.Worker.Http;
using Microsoft.DurableTask;
using Microsoft.DurableTask.Client;
using Microsoft.DurableTask.Client.Entities;
using Microsoft.DurableTask.Entities;
using Microsoft.Extensions.Logging;

namespace OrderFulfillment;

public record OrderLine(string Product, int Quantity, decimal Price);

public record Order(string OrderId, List<OrderLine> Items);

public record Payment(string OrderId, decimal Total);

/// <summary>
/// Order fulfillment with Durable Functions on a Durable Task Scheduler. POST /api/orders starts the process_order
/// orchestration, which reserves every line of the order in parallel (fan-out/fan-in), removes the reserved quantities
/// from the inventory entity of each product, waits for a manager's approval when the total exceeds ApprovalThreshold
/// (an external event raced against a timer), and then charges the payment. Everything runs on the Durable Task
/// Scheduler named by the DURABLE_TASK_SCHEDULER_CONNECTION_STRING app setting (host.json selects azureManaged).
/// </summary>
public static class OrderFunctions
{
    private const decimal ApprovalThreshold = 100;
    private static readonly TimeSpan ApprovalTimeout = TimeSpan.FromMinutes(5);
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    [Function("submit_order")]
    public static async Task<HttpResponseData> SubmitOrder(
        [HttpTrigger(AuthorizationLevel.Anonymous, "post", Route = "orders")] HttpRequestData req,
        [DurableClient] DurableTaskClient client,
        FunctionContext context)
    {
        Order? order;
        try
        {
            order = await JsonSerializer.DeserializeAsync<Order>(req.Body, Json);
        }
        catch (JsonException)
        {
            order = null;
        }
        if (order is null || string.IsNullOrEmpty(order.OrderId) || order.Items is not { Count: > 0 })
        {
            HttpResponseData invalid = req.CreateResponse(HttpStatusCode.BadRequest);
            await invalid.WriteStringAsync("An order needs an orderId and at least one item");
            return invalid;
        }
        string instanceId = await client.ScheduleNewOrchestrationInstanceAsync(
            "process_order", order, new StartOrchestrationOptions { InstanceId = $"order-{order.OrderId}" });
        context.GetLogger("submit_order").LogInformation("Started the fulfillment of order {OrderId} as instance {InstanceId}", order.OrderId, instanceId);
        return await client.CreateCheckStatusResponseAsync(req, instanceId);
    }

    [Function("get_order")]
    public static async Task<HttpResponseData> GetOrder(
        [HttpTrigger(AuthorizationLevel.Anonymous, "get", Route = "orders/{instanceId}")] HttpRequestData req,
        string instanceId,
        [DurableClient] DurableTaskClient client)
    {
        OrchestrationMetadata? metadata = await client.GetInstanceAsync(instanceId, getInputsAndOutputs: true);
        if (metadata is null)
        {
            return req.CreateResponse(HttpStatusCode.NotFound);
        }
        HttpResponseData response = req.CreateResponse(HttpStatusCode.OK);
        await response.WriteAsJsonAsync(new
        {
            instanceId = metadata.InstanceId,
            runtimeStatus = metadata.RuntimeStatus.ToString(),
            customStatus = metadata.SerializedCustomStatus is null ? (JsonElement?)null : JsonSerializer.Deserialize<JsonElement>(metadata.SerializedCustomStatus),
            output = metadata.SerializedOutput is null ? (JsonElement?)null : JsonSerializer.Deserialize<JsonElement>(metadata.SerializedOutput),
        });
        return response;
    }

    [Function("approve_order")]
    public static async Task<HttpResponseData> ApproveOrder(
        [HttpTrigger(AuthorizationLevel.Anonymous, "post", Route = "orders/{instanceId}/approve")] HttpRequestData req,
        string instanceId,
        [DurableClient] DurableTaskClient client)
    {
        string body = await req.ReadAsStringAsync() ?? "";
        JsonElement approval = string.IsNullOrWhiteSpace(body)
            ? JsonSerializer.SerializeToElement(new { approvedBy = "manager" })
            : JsonSerializer.Deserialize<JsonElement>(body);
        await client.RaiseEventAsync(instanceId, "Approval", approval);
        return req.CreateResponse(HttpStatusCode.Accepted);
    }

    [Function("get_inventory")]
    public static async Task<HttpResponseData> GetInventory(
        [HttpTrigger(AuthorizationLevel.Anonymous, "get", Route = "inventory/{product}")] HttpRequestData req,
        string product,
        [DurableClient] DurableTaskClient client)
    {
        EntityMetadata<int>? entity = await client.Entities.GetEntityAsync<int>(new EntityInstanceId("inventory", product));
        HttpResponseData response = req.CreateResponse(HttpStatusCode.OK);
        await response.WriteAsJsonAsync(new { product, stock = entity?.State ?? 0 });
        return response;
    }

    [Function("restock")]
    public static async Task<HttpResponseData> Restock(
        [HttpTrigger(AuthorizationLevel.Anonymous, "post", Route = "inventory/{product}")] HttpRequestData req,
        string product,
        [DurableClient] DurableTaskClient client)
    {
        string body = await req.ReadAsStringAsync() ?? "";
        if (!int.TryParse(body.Trim(), out int quantity))
        {
            HttpResponseData invalid = req.CreateResponse(HttpStatusCode.BadRequest);
            await invalid.WriteStringAsync("The request body must be a quantity");
            return invalid;
        }
        await client.Entities.SignalEntityAsync(new EntityInstanceId("inventory", product), "add", quantity);
        return req.CreateResponse(HttpStatusCode.Accepted);
    }

    [Function("process_order")]
    public static async Task<object> ProcessOrder([OrchestrationTrigger] TaskOrchestrationContext context)
    {
        Order order = context.GetInput<Order>()!;
        context.SetCustomStatus(new { stage = "reserving" });
        OrderLine[] lines = await Task.WhenAll(order.Items.Select(line => context.CallActivityAsync<OrderLine>("reserve_item", line)));
        decimal total = lines.Sum(line => line.Price * line.Quantity);
        foreach (OrderLine line in lines)
        {
            await context.Entities.SignalEntityAsync(new EntityInstanceId("inventory", line.Product), "remove", line.Quantity);
        }

        if (total > ApprovalThreshold)
        {
            context.SetCustomStatus(new { stage = "awaiting-approval", total });
            using var cancellation = new CancellationTokenSource();
            Task<JsonElement> approval = context.WaitForExternalEvent<JsonElement>("Approval");
            Task timeout = context.CreateTimer(context.CurrentUtcDateTime.Add(ApprovalTimeout), cancellation.Token);
            if (await Task.WhenAny(approval, timeout) == timeout)
            {
                return new { orderId = order.OrderId, status = "rejected", reason = "approval timed out", total };
            }
            cancellation.Cancel();
        }

        context.SetCustomStatus(new { stage = "charging", total });
        string receipt = await context.CallActivityAsync<string>("charge_payment", new Payment(order.OrderId, total));
        return new { orderId = order.OrderId, status = "completed", total, receipt };
    }

    [Function("reserve_item")]
    public static OrderLine ReserveItem([ActivityTrigger] OrderLine line, FunctionContext context)
    {
        context.GetLogger("reserve_item").LogInformation("Reserved {Quantity} x {Product}", line.Quantity, line.Product);
        return line;
    }

    [Function("charge_payment")]
    public static string ChargePayment([ActivityTrigger] Payment payment, FunctionContext context)
    {
        context.GetLogger("charge_payment").LogInformation("Charged {Total} for order {OrderId}", payment.Total, payment.OrderId);
        return $"receipt-{payment.OrderId}";
    }

    /// <summary>The stock of one product: add and remove change it, get reads it.</summary>
    [Function("inventory")]
    public static Task Inventory([EntityTrigger] TaskEntityDispatcher dispatcher) => dispatcher.DispatchAsync<InventoryEntity>();
}

public class InventoryEntity : TaskEntity<int>
{
    public void Add(int quantity) => State += quantity;

    public void Remove(int quantity) => State -= quantity;

    public int Get() => State;
}
