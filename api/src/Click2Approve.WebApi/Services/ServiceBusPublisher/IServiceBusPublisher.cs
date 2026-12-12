namespace Click2Approve.WebApi.Services.ServiceBusPublisher;

public interface IServiceBusPublisher
{
    /// <summary>
    /// Starts the scope in which one operation stores its changes and publishes its messages.
    /// With the transactional outbox, the scope is a database transaction: the messages are stored
    /// in the outbox table and committed together with the data by <see cref="IPublishScope.CompleteAsync"/>.
    /// With direct publishing, every message is sent immediately and the scope does nothing.
    /// </summary>
    Task<IPublishScope> BeginAsync(CancellationToken cancellationToken);

    Task PublishNotificationAsync(string correlationId, string recipientEmail, string subject, string htmlBody, CancellationToken cancellationToken);
    Task PublishWorkflowEventAsync(string correlationId, string eventType, long requestId, string actorEmail, string requesterEmail, string? payloadJson, CancellationToken cancellationToken);
}

/// <summary>
/// The unit of work of one operation. Disposing it without calling <see cref="CompleteAsync"/>
/// discards the changes and the messages (outbox) or does nothing (direct publishing).
/// </summary>
public interface IPublishScope : IAsyncDisposable
{
    Task CompleteAsync(CancellationToken cancellationToken);
}

/// <summary>
/// The scope of direct publishing: messages are already sent, so there is nothing to complete.
/// </summary>
public sealed class NoopPublishScope : IPublishScope
{
    public static readonly NoopPublishScope Instance = new();

    private NoopPublishScope()
    {
    }

    public Task CompleteAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    public ValueTask DisposeAsync() => ValueTask.CompletedTask;
}
