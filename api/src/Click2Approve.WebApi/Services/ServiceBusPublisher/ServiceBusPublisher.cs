using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Azure.Messaging.ServiceBus;

namespace Click2Approve.WebApi.Services.ServiceBusPublisher;

/// <summary>
/// Publishes notifications and workflow events to Azure Service Bus queues.
/// Registered as a singleton: senders are thread-safe and are reused for the
/// lifetime of the application instead of opening a new AMQP link per message.
/// </summary>
public sealed class ServiceBusPublisher(ServiceBusClient serviceBusClient) : IServiceBusPublisher, IAsyncDisposable
{
    private const int MaxMessageIdLength = 128;

    private readonly ServiceBusSender _notificationSender = serviceBusClient.CreateSender("approval-notifications");
    private readonly ServiceBusSender _workflowEventSender = serviceBusClient.CreateSender("workflow-events");

    public async Task PublishNotificationAsync(string correlationId, string recipientEmail, string subject, string htmlBody, CancellationToken cancellationToken)
    {
        var message = CreateMessage(correlationId, new
        {
            CorrelationId = correlationId,
            RecipientEmail = recipientEmail,
            Subject = subject,
            HtmlBody = htmlBody
        });
        await _notificationSender.SendMessageAsync(message, cancellationToken);
    }

    public async Task PublishWorkflowEventAsync(string correlationId, string eventType, long requestId, string actorEmail, string requesterEmail, string? payloadJson, CancellationToken cancellationToken)
    {
        var message = CreateMessage(correlationId, new
        {
            CorrelationId = correlationId,
            EventType = eventType,
            RequestId = requestId,
            ActorEmail = actorEmail,
            RequesterEmail = requesterEmail,
            OccurredAtUtc = DateTime.UtcNow,
            PayloadJson = payloadJson
        });
        await _workflowEventSender.SendMessageAsync(message, cancellationToken);
    }

    public async ValueTask DisposeAsync()
    {
        await _notificationSender.DisposeAsync();
        await _workflowEventSender.DisposeAsync();
    }

    /// <summary>
    /// Builds a message whose MessageId is derived from the correlation ID, so that queues with
    /// duplicate detection enabled drop re-published copies of the same logical message.
    /// </summary>
    private static ServiceBusMessage CreateMessage(string correlationId, object body)
    {
        return new ServiceBusMessage(JsonSerializer.Serialize(body))
        {
            ContentType = "application/json",
            CorrelationId = correlationId,
            MessageId = ToMessageId(correlationId)
        };
    }

    private static string ToMessageId(string correlationId)
    {
        if (correlationId.Length <= MaxMessageIdLength)
        {
            return correlationId;
        }
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(correlationId)));
    }
}
