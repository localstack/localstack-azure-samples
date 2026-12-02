namespace VacationPlanner.Services;

/// <summary>
/// Settings read from the same environment variables the Python sample uses. <see cref="Key"/> is null when the app
/// authenticates with Microsoft Entra ID, as its managed identity, instead of the account key.
/// </summary>
public sealed record CosmosOptions(string Endpoint, string? Key, string DatabaseName, string ContainerName, string Username)
{
    public static CosmosOptions FromEnvironment()
    {
        var username = Environment.GetEnvironmentVariable("LOGIN_NAME") ?? "alex";
        if (string.IsNullOrWhiteSpace(username))
        {
            throw new InvalidOperationException("Username cannot be empty");
        }

        return new CosmosOptions(
            Endpoint: Require("AZURECOSMOSDB_ENDPOINT"),
            Key: Environment.GetEnvironmentVariable("AZURECOSMOSDB_PRIMARY_KEY") is { Length: > 0 } key ? key : null,
            DatabaseName: Require("AZURECOSMOSDB_DATABASENAME"),
            ContainerName: Require("AZURECOSMOSDB_CONTAINERNAME"),
            Username: username);
    }

    private static string Require(string name) =>
        Environment.GetEnvironmentVariable(name) is { Length: > 0 } value
            ? value
            : throw new InvalidOperationException($"Missing required environment variable: {name}");
}
