namespace Click2Approve.WebApi.Services.ServiceBusPublisher;

/// <summary>
/// A no-op implementation of IServiceBusPublisher for environments where
/// Azure Service Bus is not configured (e.g., local Docker development).
/// Messages are logged but not published.
/// </summary>
public class ServiceBusPublisherStub(ILogger<ServiceBusPublisherStub> logger) : IServiceBusPublisher
{
    private readonly ILogger<ServiceBusPublisherStub> _logger = logger;

    public Task<IPublishScope> BeginAsync(CancellationToken cancellationToken)
    {
        return Task.FromResult<IPublishScope>(NoopPublishScope.Instance);
    }

    public Task PublishNotificationAsync(string correlationId, string recipientEmail, string subject, string htmlBody, CancellationToken cancellationToken)
    {
        _logger.LogWarning("ServiceBus not configured. Skipping notification {CorrelationId} to {Recipient}.", correlationId, recipientEmail);
        return Task.CompletedTask;
    }

    public Task PublishWorkflowEventAsync(string correlationId, string eventType, long requestId, string actorEmail, string requesterEmail, string? payloadJson, CancellationToken cancellationToken)
    {
        _logger.LogWarning("ServiceBus not configured. Skipping workflow event {EventType} for request {RequestId}.", eventType, requestId);
        return Task.CompletedTask;
    }
}
