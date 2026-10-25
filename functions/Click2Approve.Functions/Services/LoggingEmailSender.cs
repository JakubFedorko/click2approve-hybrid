using Microsoft.Extensions.Logging;

namespace Click2Approve.Functions.Services;

/// <summary>
/// Fallback used when Azure Communication Services is not configured. The notification
/// pipeline still runs end-to-end, but emails are logged instead of sent.
/// </summary>
public class LoggingEmailSender(ILogger<LoggingEmailSender> logger) : IEmailSender
{
    private readonly ILogger<LoggingEmailSender> _logger = logger;

    public Task SendAsync(string toAddress, string subject, string htmlBody, CancellationToken cancellationToken)
    {
        _logger.LogWarning("Email:ConnectionString not configured. Skipping email '{Subject}' to {Recipient}.", subject, toAddress);
        return Task.CompletedTask;
    }
}
