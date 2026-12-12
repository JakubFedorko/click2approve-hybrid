using System.Collections.Concurrent;
using System.Security.Cryptography;
using System.Text;
using Azure.Messaging.ServiceBus;
using Click2Approve.Functions.Models;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Options;

namespace Click2Approve.Functions.Services;

/// <summary>
/// Retry with back-off for the Service Bus–triggered functions. The built-in retry policies of Azure
/// Functions do not cover Service Bus triggers, and the broker redelivers a failed message immediately,
/// up to maxDeliveryCount, before it dead-letters it; during a provider outage, immediate redelivery
/// only repeats calls against a provider that is already failing. On a failure, this class schedules a
/// copy of the message with a growing delay and completes the original. After the last retry, it moves
/// the message to the dead-letter queue.
/// </summary>
public sealed class RetryScheduler(
    ServiceBusClient serviceBusClient,
    IOptions<RetryBackoffOptions> options,
    ILogger<RetryScheduler> logger) : IAsyncDisposable
{
    public const string RetryCountProperty = "retryCount";
    public const string OriginalMessageIdProperty = "originalMessageId";

    private const int MaxMessageIdLength = 128;
    private const int MaxDescriptionLength = 1024;

    private readonly RetryBackoffOptions _options = options.Value;
    private readonly ConcurrentDictionary<string, ServiceBusSender> _senders = new();

    public bool Enabled => _options.Enabled;

    public async Task RetryLaterAsync(string queueName, ServiceBusReceivedMessage message, ServiceBusMessageActions messageActions, Exception error, CancellationToken cancellationToken)
    {
        var retryCount = GetRetryCount(message);
        var originalMessageId = message.ApplicationProperties.TryGetValue(OriginalMessageIdProperty, out var value) && value is string id
            ? id
            : message.MessageId;
        if (retryCount >= _options.MaxRetries)
        {
            logger.LogError(error, "Message {MessageId} still fails after {Retries} retries; moving it to the dead-letter queue.", originalMessageId, retryCount);
            await messageActions.DeadLetterMessageAsync(message,
                deadLetterReason: "MaxRetriesExceeded",
                deadLetterErrorDescription: Truncate(error.Message, MaxDescriptionLength),
                cancellationToken: cancellationToken);
            return;
        }

        var delay = GetDelay(retryCount);
        var copy = new ServiceBusMessage(message)
        {
            // A new ID per retry: duplicate detection would drop a copy with the original ID. The ID is
            // deterministic, so scheduling the same retry twice (after a crash between scheduling and
            // completing) still yields one copy.
            MessageId = ToMessageId($"{originalMessageId}-retry-{retryCount + 1}")
        };
        copy.ApplicationProperties[RetryCountProperty] = retryCount + 1;
        copy.ApplicationProperties[OriginalMessageIdProperty] = originalMessageId;

        var sender = _senders.GetOrAdd(queueName, serviceBusClient.CreateSender);
        await sender.ScheduleMessageAsync(copy, DateTimeOffset.UtcNow + delay, cancellationToken);
        await messageActions.CompleteMessageAsync(message, cancellationToken);
        logger.LogWarning("Message {MessageId} failed ({Error}); retry {Retry} of {MaxRetries} scheduled in {Delay}.",
            originalMessageId, error.Message, retryCount + 1, _options.MaxRetries, delay);
    }

    /// <summary>
    /// Delay before retry n + 1: InitialDelay · 2^n, capped at MaxDelay, with random jitter.
    /// With the defaults: about 30 s, 1, 2, 4, 8 and then 10 min, i.e. about 45 min in total.
    /// </summary>
    public TimeSpan GetDelay(int retryCount)
    {
        var exponential = _options.InitialDelaySeconds * Math.Pow(2, Math.Min(retryCount, 20));
        var capped = Math.Min(exponential, _options.MaxDelaySeconds);
        var jitter = 1 + _options.JitterRatio * (2 * Random.Shared.NextDouble() - 1);
        return TimeSpan.FromSeconds(capped * jitter);
    }

    public async ValueTask DisposeAsync()
    {
        foreach (var sender in _senders.Values)
        {
            await sender.DisposeAsync();
        }
    }

    private static int GetRetryCount(ServiceBusReceivedMessage message)
    {
        return message.ApplicationProperties.TryGetValue(RetryCountProperty, out var value) && value is not null
            ? Convert.ToInt32(value)
            : 0;
    }

    private static string ToMessageId(string id)
    {
        return id.Length <= MaxMessageIdLength
            ? id
            : Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(id)));
    }

    private static string Truncate(string text, int maxLength)
    {
        return text.Length <= maxLength ? text : text[..maxLength];
    }
}
