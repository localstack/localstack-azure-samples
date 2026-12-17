namespace VacationPlanner.Services;

/// <summary>
/// Settings read from the same environment variables the Python sample uses. <see cref="AccessKey"/> is null when the
/// app authenticates with Microsoft Entra ID, as its managed identity, instead of the database's access key.
/// </summary>
public sealed record RedisOptions(string Host, int Port, string? AccessKey, string Username)
{
    public static RedisOptions FromEnvironment()
    {
        var username = Environment.GetEnvironmentVariable("LOGIN_NAME") ?? "alex";
        if (string.IsNullOrWhiteSpace(username))
        {
            throw new InvalidOperationException("Username cannot be empty");
        }

        var port = Require("AZURE_REDIS_PORT");
        return new RedisOptions(
            Host: Require("AZURE_REDIS_HOST"),
            Port: int.TryParse(port, out var value)
                ? value
                : throw new InvalidOperationException($"AZURE_REDIS_PORT is not a port: {port}"),
            AccessKey: Environment.GetEnvironmentVariable("AZURE_REDIS_ACCESS_KEY") is { Length: > 0 } key ? key : null,
            Username: username);
    }

    private static string Require(string name) =>
        Environment.GetEnvironmentVariable(name) is { Length: > 0 } value
            ? value
            : throw new InvalidOperationException($"Missing required environment variable: {name}");
}
