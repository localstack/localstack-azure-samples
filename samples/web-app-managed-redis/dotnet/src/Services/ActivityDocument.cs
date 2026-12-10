using System.Text.Json.Serialization;

namespace VacationPlanner.Services;

/// <summary>
/// The value of an activity's field in the Redis hash, the JSON shape shared with the Python sample:
/// <c>{id, username, activity, timestamp}</c>.
/// </summary>
public sealed class ActivityDocument
{
    [JsonPropertyName("id")]
    public string Id { get; set; } = "";

    [JsonPropertyName("username")]
    public string Username { get; set; } = "";

    [JsonPropertyName("activity")]
    public string Activity { get; set; } = "";

    [JsonPropertyName("timestamp")]
    public string Timestamp { get; set; } = "";
}
