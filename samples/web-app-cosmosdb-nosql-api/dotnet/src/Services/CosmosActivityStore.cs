using System.Net;
using Azure.Identity;
using Microsoft.Azure.Cosmos;
using VacationPlanner.Models;

namespace VacationPlanner.Services;

/// <summary>Activities as items in an Azure Cosmos DB for NoSQL container partitioned by <c>/username</c>.</summary>
public sealed class CosmosActivityStore : IActivityStore
{
    private readonly CosmosClient _client;
    private readonly CosmosOptions _options;
    private readonly ILogger<CosmosActivityStore> _logger;
    private Container? _container;

    public CosmosActivityStore(CosmosOptions options, ILogger<CosmosActivityStore> logger)
    {
        _options = options;
        _logger = logger;
        // Gateway mode talks plain HTTPS to the account endpoint, which is what the LocalStack emulator
        // exposes; Direct mode (the SDK default) needs the TCP replica endpoints of a real account.
        var clientOptions = new CosmosClientOptions
        {
            ConnectionMode = ConnectionMode.Gateway,
            LimitToEndpoint = true,
            // Distributed tracing is off by default in the GA SDK: on, each operation is an activity of an
            // Azure.Cosmos source, which the Microsoft OpenTelemetry Distro exports as a dependency.
            CosmosClientTelemetryOptions = new CosmosClientTelemetryOptions { DisableDistributedTracing = false },
        };
        // With the account key, the client signs its requests with it. Without one, the client authenticates with
        // Microsoft Entra ID: DefaultAzureCredential gets a token for the web app's managed identity (the one
        // AZURE_CLIENT_ID names, for a user-assigned identity), and the identity's Cosmos DB data-plane role decides
        // what it may do.
        if (options.Key is { Length: > 0 } key)
        {
            _client = new CosmosClient(options.Endpoint, key, clientOptions);
        }
        else
        {
            _logger.LogInformation("Authenticating to Azure Cosmos DB with Microsoft Entra ID");
            _client = new CosmosClient(options.Endpoint, new DefaultAzureCredential(), clientOptions);
        }
    }

    /// <summary>
    /// Reads the database and the container, and creates them only when they don't exist. A Microsoft Entra identity
    /// can't create them (Azure refuses it whatever its roles), so the deploy script creates both.
    /// </summary>
    public async Task InitializeAsync(CancellationToken cancellationToken)
    {
        var database = await _client.CreateDatabaseIfNotExistsAsync(_options.DatabaseName, cancellationToken: cancellationToken);
        var container = await database.Database.CreateContainerIfNotExistsAsync(
            new ContainerProperties(_options.ContainerName, "/username"), throughput: 400, cancellationToken: cancellationToken);
        _container = container.Container;
        _logger.LogInformation("Cosmos DB database '{Database}' and container '{Container}' are ready", _options.DatabaseName, _options.ContainerName);
    }

    public async Task<IReadOnlyList<Activity>> ListAsync(CancellationToken cancellationToken)
    {
        var query = new QueryDefinition("SELECT * FROM c WHERE c.username = @username").WithParameter("@username", _options.Username);
        var activities = new List<Activity>();
        using var iterator = Container.GetItemQueryIterator<ActivityDocument>(query);
        while (iterator.HasMoreResults)
        {
            foreach (var document in await iterator.ReadNextAsync(cancellationToken))
            {
                activities.Add(new Activity(document.Id, document.Activity));
            }
        }

        _logger.LogInformation(
            "Retrieved {Count} item(s) for user: {Username} from container '{Container}'",
            activities.Count,
            _options.Username,
            _options.ContainerName
        );
        return activities;
    }

    public async Task<string> AddAsync(string text, CancellationToken cancellationToken)
    {
        var document = new ActivityDocument
        {
            Id = ActivityId.Create(_options.Username, text),
            Username = _options.Username,
            Activity = text,
            Timestamp = DateTime.Now.ToString("yyyy-MM-ddTHH:mm:ss.ffffff"),
        };
        await Container.CreateItemAsync(document, new PartitionKey(_options.Username), cancellationToken: cancellationToken);
        _logger.LogInformation(
            "Created item {Id} in container '{Container}': {Activity}",
            document.Id,
            _options.ContainerName,
            text
        );
        ActivityTelemetry.Track(_logger, "ActivityAdded", "add", document.Id);
        return document.Id;
    }

    public async Task<bool> UpdateAsync(string id, string text, CancellationToken cancellationToken)
    {
        try
        {
            var item = await Container.ReadItemAsync<ActivityDocument>(id, new PartitionKey(_options.Username), cancellationToken: cancellationToken);
            item.Resource.Activity = text;
            await Container.ReplaceItemAsync(item.Resource, id, new PartitionKey(_options.Username), cancellationToken: cancellationToken);
            _logger.LogInformation("Updated item {Id} in container '{Container}'", id, _options.ContainerName);
            ActivityTelemetry.Track(_logger, "ActivityUpdated", "update", id);
            return true;
        }
        catch (CosmosException ex) when (ex.StatusCode == HttpStatusCode.NotFound)
        {
            return false;
        }
    }

    public async Task<bool> DeleteAsync(string id, CancellationToken cancellationToken)
    {
        try
        {
            _logger.LogInformation("Deleting item {Id} from container '{Container}'", id, _options.ContainerName);
            await Container.DeleteItemAsync<ActivityDocument>(id, new PartitionKey(_options.Username), cancellationToken: cancellationToken);
            ActivityTelemetry.Track(_logger, "ActivityDeleted", "delete", id);
            return true;
        }
        catch (CosmosException ex) when (ex.StatusCode == HttpStatusCode.NotFound)
        {
            return false;
        }
    }

    public async Task<bool> IsHealthyAsync(CancellationToken cancellationToken)
    {
        try
        {
            await Container.ReadContainerAsync(cancellationToken: cancellationToken);
            return true;
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Cosmos DB health check failed");
            return false;
        }
    }

    private Container Container => _container ?? _client.GetContainer(_options.DatabaseName, _options.ContainerName);
}
