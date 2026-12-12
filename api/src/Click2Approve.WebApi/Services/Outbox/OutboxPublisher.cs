using Click2Approve.WebApi.Models;
using Click2Approve.WebApi.Persistence;
using Click2Approve.WebApi.Services.ServiceBusPublisher;
using Microsoft.EntityFrameworkCore.Storage;

namespace Click2Approve.WebApi.Services.Outbox;

/// <summary>
/// Transactional Outbox: instead of sending messages to Service Bus during the request, the publisher
/// adds them to the outbox table of the same database context. <see cref="BeginAsync"/> opens a
/// transaction, so the business change, its audit entry and its messages are committed together or
/// not at all. The <see cref="OutboxRelay"/> sends the stored messages afterwards. The request no longer
/// waits for the broker, and a broker outage no longer fails a request whose data is already saved.
/// </summary>
public sealed class OutboxPublisher(ApiDbContext db, OutboxSignal signal) : IServiceBusPublisher
{
    private readonly ApiDbContext _db = db;
    private readonly OutboxSignal _signal = signal;

    public async Task<IPublishScope> BeginAsync(CancellationToken cancellationToken)
    {
        // Join a transaction that the caller has already started; the caller then commits it.
        if (_db.Database.CurrentTransaction is not null)
        {
            return new OutboxScope(_db, null, _signal);
        }
        var transaction = await _db.Database.BeginTransactionAsync(cancellationToken);
        return new OutboxScope(_db, transaction, _signal);
    }

    public Task PublishNotificationAsync(string correlationId, string recipientEmail, string subject, string htmlBody, CancellationToken cancellationToken)
    {
        Add(ServiceBusMessages.NotificationQueue,
            correlationId,
            ServiceBusMessages.NotificationBody(correlationId, recipientEmail, subject, htmlBody));
        return Task.CompletedTask;
    }

    public Task PublishWorkflowEventAsync(string correlationId, string eventType, long requestId, string actorEmail, string requesterEmail, string? payloadJson, CancellationToken cancellationToken)
    {
        Add(ServiceBusMessages.WorkflowEventQueue,
            correlationId,
            ServiceBusMessages.WorkflowEventBody(correlationId, eventType, requestId, actorEmail, requesterEmail, DateTime.UtcNow, payloadJson));
        return Task.CompletedTask;
    }

    private void Add(string queueName, string correlationId, string body)
    {
        _db.OutboxMessages.Add(new OutboxMessage
        {
            QueueName = queueName,
            MessageId = ServiceBusMessages.ToMessageId(correlationId),
            CorrelationId = correlationId,
            Body = body,
            CreatedAtUtc = DateTime.UtcNow
        });
    }

    private sealed class OutboxScope(ApiDbContext db, IDbContextTransaction? transaction, OutboxSignal signal) : IPublishScope
    {
        public async Task CompleteAsync(CancellationToken cancellationToken)
        {
            // Saves the outbox messages (and any change not saved yet) in the open transaction.
            await db.SaveChangesAsync(cancellationToken);
            if (transaction is null)
            {
                return;
            }
            await transaction.CommitAsync(cancellationToken);
            signal.Notify();
        }

        // Disposing an uncommitted transaction rolls it back: neither the change nor its messages are stored.
        public ValueTask DisposeAsync() => transaction?.DisposeAsync() ?? ValueTask.CompletedTask;
    }
}
