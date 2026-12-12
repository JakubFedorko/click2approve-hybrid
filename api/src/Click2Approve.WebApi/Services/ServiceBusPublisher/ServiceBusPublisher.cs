using Azure.Messaging.ServiceBus;

namespace Click2Approve.WebApi.Services.ServiceBusPublisher;

/// <summary>
/// Direct publishing (first iteration): every notification and workflow event is sent to its
/// Service Bus queue immediately, inside the HTTP request and after the database commit. A broker
/// outage at that moment fails the request although the data is already saved (dual write); the
/// transactional outbox (<see cref="Outbox.OutboxPublisher"/>) removes this window.
/// Registered as a singleton: senders are thread-safe and are reused for the lifetime of the
/// application instead of opening a new AMQP link per message. The class is deliberately not
/// disposable: requests obtain it through a scoped factory, and a scope disposes what its factory
/// returns. The senders are closed together with the <see cref="ServiceBusClient"/> on shutdown.
/// </summary>
public sealed class ServiceBusPublisher(ServiceBusClient serviceBusClient) : IServiceBusPublisher
{
    private readonly ServiceBusSender _notificationSender = serviceBusClient.CreateSender(ServiceBusMessages.NotificationQueue);
    private readonly ServiceBusSender _workflowEventSender = serviceBusClient.CreateSender(ServiceBusMessages.WorkflowEventQueue);

    /// <summary>True once a sender has been closed, i.e. when publishing would fail.</summary>
    public bool IsClosed => _notificationSender.IsClosed || _workflowEventSender.IsClosed;

    public Task<IPublishScope> BeginAsync(CancellationToken cancellationToken)
    {
        return Task.FromResult<IPublishScope>(NoopPublishScope.Instance);
    }

    public async Task PublishNotificationAsync(string correlationId, string recipientEmail, string subject, string htmlBody, CancellationToken cancellationToken)
    {
        var message = ServiceBusMessages.Create(
            ServiceBusMessages.ToMessageId(correlationId),
            correlationId,
            ServiceBusMessages.NotificationBody(correlationId, recipientEmail, subject, htmlBody));
        await _notificationSender.SendMessageAsync(message, cancellationToken);
    }

    public async Task PublishWorkflowEventAsync(string correlationId, string eventType, long requestId, string actorEmail, string requesterEmail, string? payloadJson, CancellationToken cancellationToken)
    {
        var message = ServiceBusMessages.Create(
            ServiceBusMessages.ToMessageId(correlationId),
            correlationId,
            ServiceBusMessages.WorkflowEventBody(correlationId, eventType, requestId, actorEmail, requesterEmail, DateTime.UtcNow, payloadJson));
        await _workflowEventSender.SendMessageAsync(message, cancellationToken);
    }
}
