using Click2Approve.WebApi.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Options;

namespace Click2Approve.WebApi.Services.Outbox;

/// <summary>
/// Relay of the transactional outbox: reads unsent messages in insertion order, sends them to
/// Service Bus and marks them as sent. It runs inside the API because the API already runs
/// continuously and owns the transaction that writes the outbox; a timer-triggered function polling
/// every few seconds would keep the Functions tier busy even when nothing happens.
/// Delivery is at least once: a crash after sending but before marking resends the message, and the
/// queue's duplicate detection drops the copy because its MessageId is deterministic.
/// </summary>
public sealed class OutboxRelay(
    IServiceScopeFactory scopeFactory,
    IOutboxTransport transport,
    OutboxSignal signal,
    IOptions<OutboxOptions> options,
    ILogger<OutboxRelay> logger) : BackgroundService
{
    private readonly OutboxOptions _options = options.Value;

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        if (!_options.Enabled || !_options.RelayEnabled)
        {
            return;
        }

        var pollInterval = TimeSpan.FromMilliseconds(_options.PollIntervalMs);
        var nextCleanup = DateTime.UtcNow;
        var consecutiveFailures = 0;
        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                var sent = await DispatchBatchAsync(stoppingToken);
                consecutiveFailures = 0;
                if (sent >= _options.BatchSize)
                {
                    continue; // more messages are waiting
                }
                if (DateTime.UtcNow >= nextCleanup)
                {
                    await DeleteSentMessagesAsync(stoppingToken);
                    nextCleanup = DateTime.UtcNow.AddMinutes(_options.CleanupIntervalMinutes);
                }
                await signal.WaitAsync(pollInterval, stoppingToken);
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
            {
                break;
            }
            catch (Exception ex)
            {
                // Service Bus or the database is unavailable. The messages stay in the outbox; retry with
                // exponential back-off and ignore new signals meanwhile, so that every request does not
                // trigger another attempt against a broker that is already failing.
                consecutiveFailures++;
                var delay = GetRetryDelay(consecutiveFailures);
                logger.LogWarning(ex, "Outbox relay failed {Failures} time(s) in a row; next attempt in {Delay}.", consecutiveFailures, delay);
                try
                {
                    await Task.Delay(delay, stoppingToken);
                }
                catch (OperationCanceledException)
                {
                    break;
                }
            }
        }
    }

    /// <summary>
    /// Sends one batch of unsent messages. Returns the number of messages sent.
    /// </summary>
    public async Task<int> DispatchBatchAsync(CancellationToken cancellationToken)
    {
        using var scope = scopeFactory.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<ApiDbContext>();
        var pending = await db.OutboxMessages
            .Where(m => m.SentAtUtc == null)
            .OrderBy(m => m.Id)
            .Take(_options.BatchSize)
            .ToListAsync(cancellationToken);
        if (pending.Count == 0)
        {
            return 0;
        }

        // One send per queue; each group is marked as sent right after its send, so that a failure of
        // the other queue does not cause this group to be sent again.
        foreach (var group in pending.GroupBy(m => m.QueueName))
        {
            var messages = group.ToList();
            await transport.SendAsync(group.Key, messages, cancellationToken);
            var sentAtUtc = DateTime.UtcNow;
            foreach (var message in messages)
            {
                message.SentAtUtc = sentAtUtc;
            }
            await db.SaveChangesAsync(CancellationToken.None);
        }
        return pending.Count;
    }

    private async Task DeleteSentMessagesAsync(CancellationToken cancellationToken)
    {
        using var scope = scopeFactory.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<ApiDbContext>();
        var cutoff = DateTime.UtcNow.AddHours(-_options.RetentionHours);
        var deleted = await db.OutboxMessages
            .Where(m => m.SentAtUtc != null && m.SentAtUtc < cutoff)
            .ExecuteDeleteAsync(cancellationToken);
        if (deleted > 0)
        {
            logger.LogInformation("Deleted {Count} sent outbox message(s) older than {Hours} h.", deleted, _options.RetentionHours);
        }
    }

    private TimeSpan GetRetryDelay(int consecutiveFailures)
    {
        var exponent = Math.Min(consecutiveFailures - 1, 16);
        var delayMs = Math.Min(_options.PollIntervalMs * Math.Pow(2, exponent), _options.MaxRetryDelayMs);
        return TimeSpan.FromMilliseconds(delayMs);
    }
}
