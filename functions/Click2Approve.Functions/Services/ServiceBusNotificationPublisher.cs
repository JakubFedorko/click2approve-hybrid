using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Azure.Messaging.ServiceBus;
using Click2Approve.Functions.Models;

namespace Click2Approve.Functions.Services;

/// <summary>
/// Singleton publisher that reuses one sender for the lifetime of the worker process
/// instead of opening a new AMQP link for every message.
/// </summary>
public sealed class ServiceBusNotificationPublisher(ServiceBusClient serviceBusClient) : INotificationPublisher, IAsyncDisposable
{
    private const int MaxMessageIdLength = 128;

    private readonly ServiceBusSender _sender = serviceBusClient.CreateSender("approval-notifications");

    public async Task PublishAsync(NotificationMessage notification, CancellationToken cancellationToken)
    {
        // MessageId is derived from the correlation ID, so queues with duplicate detection
        // enabled drop a second copy (e.g. a timer that fires twice for the same day).
        var message = new ServiceBusMessage(JsonSerializer.Serialize(notification))
        {
            ContentType = "application/json",
            CorrelationId = notification.CorrelationId,
            MessageId = ToMessageId(notification.CorrelationId)
        };
        await _sender.SendMessageAsync(message, cancellationToken);
    }

    public ValueTask DisposeAsync() => _sender.DisposeAsync();

    private static string ToMessageId(string correlationId)
    {
        if (correlationId.Length <= MaxMessageIdLength)
        {
            return correlationId;
        }
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(correlationId)));
    }
}
