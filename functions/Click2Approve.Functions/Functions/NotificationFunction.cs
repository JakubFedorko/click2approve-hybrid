using Azure.Messaging.ServiceBus;
using Click2Approve.Functions.Models;
using Click2Approve.Functions.Services;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Extensions.Logging;

namespace Click2Approve.Functions.Functions;

public class NotificationFunction(IEmailSender emailSender, RetryScheduler retryScheduler, ILogger<NotificationFunction> logger)
{
    public const string QueueName = "approval-notifications";

    private readonly IEmailSender _emailSender = emailSender;
    private readonly RetryScheduler _retryScheduler = retryScheduler;
    private readonly ILogger<NotificationFunction> _logger = logger;

    // The function settles the message itself (AutoCompleteMessages = false), so that a failure can be
    // retried later instead of being redelivered at once.
    [Function("SendNotification")]
    public async Task Run(
        [ServiceBusTrigger(QueueName, Connection = "ServiceBusConnection", AutoCompleteMessages = false)]
        ServiceBusReceivedMessage message,
        ServiceBusMessageActions messageActions,
        FunctionContext context)
    {
        var notification = await MessageBody.ReadOrDeadLetterAsync<NotificationMessage>(message, messageActions, _logger, context.CancellationToken);
        if (notification is null)
        {
            return;
        }

        _logger.LogInformation("Processing notification {CorrelationId} for {RecipientEmail}", notification.CorrelationId, notification.RecipientEmail);
        try
        {
            await _emailSender.SendAsync(notification.RecipientEmail, notification.Subject, notification.HtmlBody, context.CancellationToken);
        }
        catch (Exception ex) when (_retryScheduler.Enabled && !context.CancellationToken.IsCancellationRequested)
        {
            await _retryScheduler.RetryLaterAsync(QueueName, message, messageActions, ex, context.CancellationToken);
            return;
        }
        catch
        {
            // Without back-off (first iteration): Service Bus redelivers the message immediately,
            // up to maxDeliveryCount, and then moves it to the dead-letter queue.
            await messageActions.AbandonMessageAsync(message);
            throw;
        }
        await messageActions.CompleteMessageAsync(message, context.CancellationToken);
    }
}
