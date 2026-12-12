namespace Click2Approve.WebApi.Services.Outbox;

/// <summary>
/// Settings of the transactional outbox (configuration section <c>Reliability:Outbox</c>).
/// </summary>
public sealed class OutboxOptions
{
    public const string SectionName = "Reliability:Outbox";

    /// <summary>
    /// True: messages are stored in the outbox table in the transaction of the business change and
    /// relayed to Service Bus in the background. False: messages are sent directly inside the request
    /// after the commit (first iteration).
    /// </summary>
    public bool Enabled { get; set; }

    /// <summary>
    /// Runs the relay in this process. With several API instances, all relays may run; a message that two
    /// relays send at the same time is dropped as a duplicate by the queue (deterministic MessageId).
    /// </summary>
    public bool RelayEnabled { get; set; } = true;

    /// <summary>
    /// Fallback polling interval. After its own commits, the API wakes the relay immediately.
    /// </summary>
    public int PollIntervalMs { get; set; } = 1000;

    /// <summary>
    /// Maximum number of messages read and sent per relay iteration.
    /// </summary>
    public int BatchSize { get; set; } = 100;

    /// <summary>
    /// Upper bound of the relay's back-off when Service Bus or the database is unavailable.
    /// </summary>
    public int MaxRetryDelayMs { get; set; } = 30000;

    /// <summary>
    /// How long sent messages are kept (for diagnostics) before they are deleted.
    /// </summary>
    public int RetentionHours { get; set; } = 168;

    public int CleanupIntervalMinutes { get; set; } = 60;
}
