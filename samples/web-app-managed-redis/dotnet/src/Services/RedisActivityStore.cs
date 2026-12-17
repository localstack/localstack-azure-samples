using System.Text.Json;
using Azure.Identity;
using OpenTelemetry.Instrumentation.StackExchangeRedis;
using StackExchange.Redis;
using VacationPlanner.Models;

namespace VacationPlanner.Services;

/// <summary>
/// Activities as the fields of one Redis hash per user, <c>vacationplanner:activities:{username}</c>, in an Azure
/// Managed Redis database: the id of each activity names a field, whose value is the activity as JSON.
/// </summary>
public sealed class RedisActivityStore(
    RedisOptions options,
    ILogger<RedisActivityStore> logger,
    StackExchangeRedisInstrumentation? instrumentation = null) : IActivityStore, IAsyncDisposable
{
    // Writes a field of a hash only while the field exists, in one atomic step: an update never brings back an activity
    // deleted since it was read. KEYS[1] is the hash, ARGV[1] the field and ARGV[2] its new value; it returns 1 when it
    // wrote the field, 0 when the field was gone.
    private const string UpdateIfExistsScript = """
        if redis.call('HEXISTS', KEYS[1], ARGV[1]) == 1 then
            redis.call('HSET', KEYS[1], ARGV[1], ARGV[2])
            return 1
        end
        return 0
        """;

    private readonly RedisKey _key = $"vacationplanner:activities:{options.Username}";
    private readonly SemaphoreSlim _connecting = new(1, 1);
    private ConnectionMultiplexer? _connection;

    /// <summary>
    /// Connects to the database and PINGs it. Azure Managed Redis serves TLS only, on the host name of the cluster and the
    /// port of its database. With the access key, the client authenticates with <c>AUTH &lt;key&gt;</c>. Without one, it
    /// authenticates with Microsoft Entra ID: DefaultAzureCredential gets a token for the web app's managed identity (the
    /// one AZURE_CLIENT_ID names, for a user-assigned identity), and the client sends <c>AUTH &lt;object id&gt;
    /// &lt;token&gt;</c>, renewing the token before it expires. The access policy assignment of the identity decides what
    /// it may do.
    /// </summary>
    public async Task InitializeAsync(CancellationToken cancellationToken)
    {
        var database = await GetDatabaseAsync(cancellationToken);
        var latency = await database.PingAsync();
        logger.LogInformation(
            "Azure Managed Redis database at {Host}:{Port} answered PING in {Latency:0.0}ms",
            options.Host,
            options.Port,
            latency.TotalMilliseconds);
    }

    public async Task<IReadOnlyList<Activity>> ListAsync(CancellationToken cancellationToken)
    {
        var database = await GetDatabaseAsync(cancellationToken);
        var entries = await database.HashGetAllAsync(_key);
        var activities = entries
            .Select(entry => JsonSerializer.Deserialize<ActivityDocument>(entry.Value.ToString())!)
            .OrderBy(document => document.Timestamp, StringComparer.Ordinal)
            .Select(document => new Activity(document.Id, document.Activity, document.Timestamp))
            .ToList();

        logger.LogInformation(
            "Retrieved {Count} item(s) for user: {Username} from hash '{Key}'",
            activities.Count,
            options.Username,
            _key.ToString());
        return activities;
    }

    public async Task<string> AddAsync(string text, CancellationToken cancellationToken)
    {
        // The id hashes the same timestamp the activity is stored with, as in the Python sample
        var timestamp = DateTime.Now.ToString("yyyy-MM-ddTHH:mm:ss.ffffff");
        var document = new ActivityDocument
        {
            Id = ActivityId.Create(options.Username, text, timestamp),
            Username = options.Username,
            Activity = text,
            Timestamp = timestamp,
        };
        var database = await GetDatabaseAsync(cancellationToken);
        await database.HashSetAsync(_key, document.Id, JsonSerializer.Serialize(document));
        logger.LogInformation("Created item {Id} in hash '{Key}': {Activity}", document.Id, _key.ToString(), text);
        ActivityTelemetry.Track(logger, "ActivityAdded", "add", document.Id);
        return document.Id;
    }

    public async Task<bool> UpdateAsync(string id, string text, CancellationToken cancellationToken)
    {
        var database = await GetDatabaseAsync(cancellationToken);
        var value = await database.HashGetAsync(_key, id);
        if (value.IsNull)
        {
            return false;
        }

        var document = JsonSerializer.Deserialize<ActivityDocument>(value.ToString())!;
        document.Activity = text;
        var written = await database.ScriptEvaluateAsync(
            UpdateIfExistsScript, new RedisKey[] { _key }, new RedisValue[] { id, JsonSerializer.Serialize(document) });
        if ((int)written == 0)
        {
            return false;
        }

        logger.LogInformation("Updated item {Id} in hash '{Key}'", id, _key.ToString());
        ActivityTelemetry.Track(logger, "ActivityUpdated", "update", id);
        return true;
    }

    public async Task<bool> DeleteAsync(string id, CancellationToken cancellationToken)
    {
        logger.LogInformation("Deleting item {Id} from hash '{Key}'", id, _key.ToString());
        var database = await GetDatabaseAsync(cancellationToken);
        if (!await database.HashDeleteAsync(_key, id))
        {
            return false;
        }

        ActivityTelemetry.Track(logger, "ActivityDeleted", "delete", id);
        return true;
    }

    public async Task<bool> IsHealthyAsync(CancellationToken cancellationToken)
    {
        try
        {
            var database = await GetDatabaseAsync(cancellationToken);
            await database.PingAsync();
            return true;
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Azure Managed Redis health check failed");
            return false;
        }
    }

    public async ValueTask DisposeAsync()
    {
        if (_connection is not null)
        {
            await _connection.DisposeAsync();
        }
    }

    private async Task<IDatabase> GetDatabaseAsync(CancellationToken cancellationToken)
    {
        if (_connection is { } connected)
        {
            return connected.GetDatabase();
        }

        await _connecting.WaitAsync(cancellationToken);
        try
        {
            if (_connection is null)
            {
                var configuration = new ConfigurationOptions
                {
                    EndPoints = { { options.Host, options.Port } },
                    Ssl = true,
                    // Keep trying in the background rather than fail when the first connection fails: on Azure, a new
                    // access policy assignment can take a few minutes to take effect
                    AbortOnConnectFail = false,
                };
                if (options.AccessKey is { Length: > 0 } key)
                {
                    configuration.Password = key;
                }
                else
                {
                    logger.LogInformation("Authenticating to Azure Managed Redis with Microsoft Entra ID");
                    await configuration.ConfigureForAzureWithTokenCredentialAsync(new DefaultAzureCredential());
                }

                var connection = await ConnectionMultiplexer.ConnectAsync(configuration);
                // The Redis instrumentation of OpenTelemetry sends the commands of this connection to Application
                // Insights as dependencies
                instrumentation?.AddConnection(connection);
                _connection = connection;
            }

            return _connection.GetDatabase();
        }
        finally
        {
            _connecting.Release();
        }
    }
}
