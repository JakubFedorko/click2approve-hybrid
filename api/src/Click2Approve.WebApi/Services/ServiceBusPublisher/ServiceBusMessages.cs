using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Azure.Messaging.ServiceBus;

namespace Click2Approve.WebApi.Services.ServiceBusPublisher;

/// <summary>
/// Builds the queue names, bodies and message IDs of the messages the API publishes. Direct publishing
/// and the transactional outbox both use this class, so the Functions receive identical messages
/// whichever path is configured.
/// </summary>
public static class ServiceBusMessages
{
    public const string NotificationQueue = "approval-notifications";
    public const string WorkflowEventQueue = "workflow-events";

    private const int MaxMessageIdLength = 128;

    public static string NotificationBody(string correlationId, string recipientEmail, string subject, string htmlBody)
    {
        return JsonSerializer.Serialize(new
        {
            CorrelationId = correlationId,
            RecipientEmail = recipientEmail,
            Subject = subject,
            HtmlBody = htmlBody
        });
    }

    public static string WorkflowEventBody(string correlationId, string eventType, long requestId, string actorEmail, string requesterEmail, DateTime occurredAtUtc, string? payloadJson)
    {
        return JsonSerializer.Serialize(new
        {
            CorrelationId = correlationId,
            EventType = eventType,
            RequestId = requestId,
            ActorEmail = actorEmail,
            RequesterEmail = requesterEmail,
            OccurredAtUtc = occurredAtUtc,
            PayloadJson = payloadJson
        });
    }

    /// <summary>
    /// Creates the Service Bus message for an already serialized body.
    /// </summary>
    public static ServiceBusMessage Create(string messageId, string correlationId, string body)
    {
        return new ServiceBusMessage(body)
        {
            ContentType = "application/json",
            CorrelationId = correlationId,
            MessageId = messageId
        };
    }

    /// <summary>
    /// Derives the MessageId from the correlation ID, so that queues with duplicate detection enabled
    /// drop re-published copies of the same logical message. Service Bus limits MessageId to 128
    /// characters; longer IDs are replaced by their SHA-256 hash.
    /// </summary>
    public static string ToMessageId(string correlationId)
    {
        if (correlationId.Length <= MaxMessageIdLength)
        {
            return correlationId;
        }
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(correlationId)));
    }
}
