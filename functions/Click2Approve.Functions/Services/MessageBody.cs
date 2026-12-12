using System.Text.Json;
using Azure.Messaging.ServiceBus;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Extensions.Logging;

namespace Click2Approve.Functions.Services;

/// <summary>
/// Reads the JSON body of a Service Bus message. A body that cannot be read is moved to the dead-letter
/// queue at once, because no retry can make it valid.
/// </summary>
public static class MessageBody
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);

    public static async Task<T?> ReadOrDeadLetterAsync<T>(ServiceBusReceivedMessage message, ServiceBusMessageActions messageActions, ILogger logger, CancellationToken cancellationToken)
        where T : class
    {
        try
        {
            var value = message.Body.ToObjectFromJson<T>(JsonOptions);
            if (value is not null)
            {
                return value;
            }
        }
        catch (JsonException ex)
        {
            logger.LogError(ex, "Message {MessageId} has an invalid body.", message.MessageId);
        }
        await messageActions.DeadLetterMessageAsync(message,
            deadLetterReason: "InvalidPayload",
            deadLetterErrorDescription: $"The body is not a valid {typeof(T).Name}.",
            cancellationToken: cancellationToken);
        return null;
    }
}
