namespace Click2Approve.Functions.Models;

/// <summary>
/// Connection settings for the shared MySQL database used by the timer-triggered functions.
/// </summary>
public sealed record DatabaseSettings(string ConnectionString)
{
    public bool IsConfigured => !string.IsNullOrWhiteSpace(ConnectionString);
}
