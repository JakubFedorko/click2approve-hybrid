using Click2Approve.Functions.Models;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Extensions.Logging;

namespace Click2Approve.Functions.Functions;

public class WorkflowEventFunction(ILogger<WorkflowEventFunction> logger)
{
    private readonly ILogger<WorkflowEventFunction> _logger = logger;

    [Function("ProcessWorkflowEvent")]
    public Task Run(
        [ServiceBusTrigger("workflow-events", Connection = "ServiceBusConnection")]
        WorkflowEvent workflowEvent)
    {
        _logger.LogInformation("Processing workflow event {EventType} for request {RequestId} (correlation: {CorrelationId})",
            workflowEvent.EventType,
            workflowEvent.RequestId,
            workflowEvent.CorrelationId);

        // TODO: Implement event-type routing and side effects:
        // - audit updates
        // - aggregate status updates
        // - enqueue follow-up notifications
        return Task.CompletedTask;
    }
}
