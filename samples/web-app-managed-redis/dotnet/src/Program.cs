using System.Diagnostics;
using Microsoft.OpenTelemetry;
using OpenTelemetry.Instrumentation.StackExchangeRedis;
using OpenTelemetry.Metrics;
using OpenTelemetry.Trace;
using VacationPlanner.Services;

var builder = WebApplication.CreateBuilder(args);

// When App Service passes the connection string of the Application Insights resource, the Microsoft OpenTelemetry
// Distro sends to Application Insights the requests the app serves, its log records (traces), the exceptions it logs,
// and the custom events and the custom metric of ActivityTelemetry. The distro does not trace StackExchange.Redis, so
// the Redis instrumentation of OpenTelemetry adds the app's calls to Azure Managed Redis as dependencies.
if (!string.IsNullOrEmpty(builder.Configuration["APPLICATIONINSIGHTS_CONNECTION_STRING"]))
{
    // The distro exports the custom metrics of the meters it's told about, and the traces of the instrumentations added
    // to its tracer provider. The Redis instrumentation registers itself as a service, so it is added right away rather
    // than once the service provider exists.
    builder.Services.ConfigureOpenTelemetryMeterProvider(
        (_, meterProvider) => meterProvider.AddMeter(ActivityTelemetry.MeterName));
    builder.Services.ConfigureOpenTelemetryTracerProvider(
        tracerProvider => tracerProvider.AddRedisInstrumentation());
    builder.UseMicrosoftOpenTelemetry(options =>
    {
        options.Exporters = ExportTarget.AzureMonitor;
    });
}

// Code deployments built by Oryx export ASPNETCORE_URLS; custom images and local runs only set PORT.
if (Environment.GetEnvironmentVariable("ASPNETCORE_URLS") is null
    && Environment.GetEnvironmentVariable("PORT") is { Length: > 0 } port)
{
    builder.WebHost.UseUrls($"http://*:{port}");
}

// Read and validate the configuration up front so a misconfigured deployment fails at startup.
var redisOptions = RedisOptions.FromEnvironment();

builder.Services.AddRazorPages();
// The store connects on its first use and hands its connection to the Redis instrumentation, when there is one
builder.Services.AddSingleton<IActivityStore>(sp =>
    new RedisActivityStore(
        redisOptions,
        sp.GetRequiredService<ILogger<RedisActivityStore>>(),
        sp.GetService<StackExchangeRedisInstrumentation>()));
// On Azure, a new access policy assignment of the app's managed identity can take a few minutes to take effect, and
// until then Azure Managed Redis refuses the identity: the store is tried in the background for two minutes. Past them
// the app logs the failure and keeps running, and /health answers 503 until Azure Managed Redis lets it in.
builder.Services.AddHostedService(sp =>
    new StoreInitializer(sp.GetRequiredService<IActivityStore>(), sp.GetRequiredService<ILogger<StoreInitializer>>(),
        attempts: 12, delay: TimeSpan.FromSeconds(10)));

var app = builder.Build();

// One log line per request, the equivalent of the gunicorn access log the Python sample produces.
var requestLogger = app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("VacationPlanner.Requests");
app.Use(
    async (context, next) =>
    {
        var started = Stopwatch.GetTimestamp();
        await next();
        requestLogger.LogInformation(
            "{Method} {Path} -> {StatusCode} in {Elapsed:0.0}ms",
            context.Request.Method,
            context.Request.Path,
            context.Response.StatusCode,
            Stopwatch.GetElapsedTime(started).TotalMilliseconds
        );
    }
);

app.UseStaticFiles();
app.MapRazorPages();

// The activities of the user as JSON, oldest first: what the validation script reads back.
app.MapGet("/api/activities", async (IActivityStore store, ILogger<Program> logger, CancellationToken cancellationToken) =>
{
    try
    {
        var activities = await store.ListAsync(cancellationToken);
        return Results.Json(activities.Select(activity =>
            new { id = activity.Id, activity = activity.Text, timestamp = activity.Timestamp }));
    }
    catch (Exception ex) when (ex is not OperationCanceledException)
    {
        logger.LogError(ex, "Failed to read the activities.");
        return Results.Json(new { error = "Failed to load the activities." }, statusCode: StatusCodes.Status503ServiceUnavailable);
    }
});

app.MapGet("/health", async (IActivityStore store, CancellationToken cancellationToken) =>
    await store.IsHealthyAsync(cancellationToken)
        ? Results.Json(new { status = "ok" })
        : Results.Json(new { status = "unavailable" }, statusCode: StatusCodes.Status503ServiceUnavailable));

app.Run();
