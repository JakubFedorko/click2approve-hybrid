namespace Click2Approve.Functions.Models;

/// <summary>
/// Settings of the retry with back-off for Service Bus–triggered functions
/// (configuration section <c>Reliability:RetryBackoff</c>).
/// </summary>
public sealed class RetryBackoffOptions
{
    public const string SectionName = "Reliability:RetryBackoff";

    /// <summary>
    /// True: a failed message is scheduled again with a growing delay. False: the message is abandoned
    /// and Service Bus redelivers it immediately, up to the queue's maxDeliveryCount (first iteration).
    /// </summary>
    public bool Enabled { get; set; } = true;

    /// <summary>
    /// Number of delayed retries before the message is moved to the dead-letter queue.
    /// </summary>
    public int MaxRetries { get; set; } = 8;

    /// <summary>
    /// Delay before the first retry; every further retry doubles it.
    /// </summary>
    public int InitialDelaySeconds { get; set; } = 30;

    public int MaxDelaySeconds { get; set; } = 600;

    /// <summary>
    /// Random variation of each delay (0.2 = ±20 %), so that messages that failed together do not
    /// all retry at the same moment.
    /// </summary>
    public double JitterRatio { get; set; } = 0.2;
}
