using System.Collections.Concurrent;
using Azure.Messaging.ServiceBus;
using Click2Approve.WebApi.Models;
using Click2Approve.WebApi.Services.ServiceBusPublisher;

namespace Click2Approve.WebApi.Services.Outbox;

/// <summary>
/// Sends stored outbox messages to a queue.
/// </summary>
public interface IOutboxTransport
{
    Task SendAsync(string queueName, IReadOnlyList<OutboxMessage> messages, CancellationToken cancellationToken);
}

/// <summary>
/// Sends outbox messages to Service Bus in batches: one broker operation per batch instead of one
/// per message, which also removes the per-approver cost of direct publishing.
/// </summary>
public sealed class ServiceBusOutboxTransport(ServiceBusClient serviceBusClient) : IOutboxTransport, IAsyncDisposable
{
    private readonly ConcurrentDictionary<string, ServiceBusSender> _senders = new();

    public async Task SendAsync(string queueName, IReadOnlyList<OutboxMessage> messages, CancellationToken cancellationToken)
    {
        var sender = _senders.GetOrAdd(queueName, serviceBusClient.CreateSender);
        var batch = await sender.CreateMessageBatchAsync(cancellationToken);
        try
        {
            foreach (var stored in messages)
            {
                var message = ServiceBusMessages.Create(stored.MessageId, stored.CorrelationId, stored.Body);
                if (batch.TryAddMessage(message))
                {
                    continue;
                }
                if (batch.Count == 0)
                {
                    throw new InvalidOperationException($"Outbox message {stored.Id} is larger than the maximum Service Bus message size.");
                }
                // The batch is full: send it and start a new one with this message.
                await sender.SendMessagesAsync(batch, cancellationToken);
                batch.Dispose();
                batch = await sender.CreateMessageBatchAsync(cancellationToken);
                if (!batch.TryAddMessage(message))
                {
                    throw new InvalidOperationException($"Outbox message {stored.Id} is larger than the maximum Service Bus message size.");
                }
            }
            if (batch.Count > 0)
            {
                await sender.SendMessagesAsync(batch, cancellationToken);
            }
        }
        finally
        {
            batch.Dispose();
        }
    }

    public async ValueTask DisposeAsync()
    {
        foreach (var sender in _senders.Values)
        {
            await sender.DisposeAsync();
        }
    }
}

/// <summary>
/// Used when Service Bus is not configured (e.g., local development): messages are logged and
/// marked as sent.
/// </summary>
public sealed class LoggingOutboxTransport(ILogger<LoggingOutboxTransport> logger) : IOutboxTransport
{
    public Task SendAsync(string queueName, IReadOnlyList<OutboxMessage> messages, CancellationToken cancellationToken)
    {
        logger.LogWarning("ServiceBus not configured. Skipping {Count} outbox message(s) for {Queue}.", messages.Count, queueName);
        return Task.CompletedTask;
    }
}
