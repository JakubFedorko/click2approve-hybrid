using Click2Approve.Functions.Models;
using Click2Approve.Functions.Services;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Extensions.Logging;

namespace Click2Approve.Functions.Functions;

public class NotificationFunction(IEmailSender emailSender, ILogger<NotificationFunction> logger)
{
    private readonly IEmailSender _emailSender = emailSender;
    private readonly ILogger<NotificationFunction> _logger = logger;

    [Function("SendNotification")]
    public async Task Run(
        [ServiceBusTrigger("approval-notifications", Connection = "ServiceBusConnection")]
        NotificationMessage message,
        FunctionContext context)
    {
        _logger.LogInformation("Processing notification {CorrelationId} for {RecipientEmail}", message.CorrelationId, message.RecipientEmail);
        await _emailSender.SendAsync(message.RecipientEmail, message.Subject, message.HtmlBody, context.CancellationToken);
    }
}
