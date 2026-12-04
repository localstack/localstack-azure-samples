namespace VacationPlanner.Models;

/// <summary>
/// A planned vacation activity: the store's identifier, the free-text description, and when it was added (ISO 8601).
/// </summary>
public sealed record Activity(string Id, string Text, string Timestamp);
