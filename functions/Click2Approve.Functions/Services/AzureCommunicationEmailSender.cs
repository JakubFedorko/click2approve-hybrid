using Azure.Communication.Email;
using Microsoft.Extensions.Configuration;

namespace Click2Approve.Functions.Services;

public class AzureCommunicationEmailSender(EmailClient emailClient, IConfiguration configuration) : IEmailSender
{
    private readonly EmailClient _emailClient = emailClient;
    private readonly IConfiguration _configuration = configuration;

    public async Task SendAsync(string toAddress, string subject, string htmlBody, CancellationToken cancellationToken)
    {
        var from = _configuration["Email:FromAddress"] ?? throw new InvalidOperationException("Email:FromAddress is not configured.");

        await _emailClient.SendAsync(
            Azure.WaitUntil.Started,
            senderAddress: from,
            recipientAddress: toAddress,
            subject: subject,
            htmlContent: htmlBody,
            cancellationToken: cancellationToken);
    }
}
