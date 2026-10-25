namespace Click2Approve.WebApi.Services.ServiceBusPublisher;

public interface IServiceBusPublisher
{
    Task PublishNotificationAsync(string correlationId, string recipientEmail, string subject, string htmlBody, CancellationToken cancellationToken);
    Task PublishWorkflowEventAsync(string correlationId, string eventType, long requestId, string actorEmail, string requesterEmail, string? payloadJson, CancellationToken cancellationToken);
}
