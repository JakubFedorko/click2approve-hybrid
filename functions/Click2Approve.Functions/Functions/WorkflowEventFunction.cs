using Click2Approve.Functions.Models;
using Click2Approve.Functions.Services;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Extensions.Logging;

namespace Click2Approve.Functions.Functions;

public class WorkflowEventFunction(INotificationPublisher notificationPublisher, ILogger<WorkflowEventFunction> logger)
{
    private readonly INotificationPublisher _notificationPublisher = notificationPublisher;
    private readonly ILogger<WorkflowEventFunction> _logger = logger;

    [Function("ProcessWorkflowEvent")]
    public async Task Run(
        [ServiceBusTrigger("workflow-events", Connection = "ServiceBusConnection")]
        WorkflowEvent workflowEvent,
        FunctionContext context)
    {
        _logger.LogInformation("Processing workflow event {EventType} for request {RequestId} (correlation: {CorrelationId})",
            workflowEvent.EventType,
            workflowEvent.RequestId,
            workflowEvent.CorrelationId);

        switch (workflowEvent.EventType)
        {
            case "RequestSubmitted":
                _logger.LogInformation("Request {RequestId} submitted by {Actor}", workflowEvent.RequestId, workflowEvent.ActorEmail);
                break;

            case "TaskApproved":
                _logger.LogInformation("Task approved by {Actor} for request {RequestId}", workflowEvent.ActorEmail, workflowEvent.RequestId);
                break;

            case "TaskRejected":
                _logger.LogInformation("Task rejected by {Actor} for request {RequestId}", workflowEvent.ActorEmail, workflowEvent.RequestId);
                break;

            case "RequestCompleted":
                await EnqueueFollowUpNotificationAsync(workflowEvent, "Your approval request has been fully approved.", context.CancellationToken);
                break;

            case "RequestRejected":
                await EnqueueFollowUpNotificationAsync(workflowEvent, "Your approval request has been rejected.", context.CancellationToken);
                break;

            case "RequestDeleted":
                _logger.LogInformation("Request {RequestId} deleted by {Actor}", workflowEvent.RequestId, workflowEvent.ActorEmail);
                break;

            default:
                _logger.LogWarning("Unknown workflow event type: {EventType}", workflowEvent.EventType);
                break;
        }
    }

    private async Task EnqueueFollowUpNotificationAsync(WorkflowEvent workflowEvent, string message, CancellationToken cancellationToken)
    {
        // The outcome is addressed to the requester (request author), not to the approver who triggered it.
        if (string.IsNullOrEmpty(workflowEvent.RequesterEmail))
        {
            _logger.LogWarning("Workflow event {CorrelationId} has no requester email; follow-up notification skipped.", workflowEvent.CorrelationId);
            return;
        }

        var notification = new NotificationMessage
        {
            CorrelationId = $"{workflowEvent.RequestId}-{workflowEvent.EventType.ToLower()}-followup",
            RecipientEmail = workflowEvent.RequesterEmail.ToLower(),
            Subject = $"Approval request #{workflowEvent.RequestId} — {workflowEvent.EventType}",
            HtmlBody = $"<div style=\"font-family: Arial, sans-serif; font-size: 14px;\"><p>{message}</p></div>"
        };
        await _notificationPublisher.PublishAsync(notification, cancellationToken);
        _logger.LogInformation("Enqueued follow-up notification for {Recipient}", notification.RecipientEmail);
    }
}
