namespace Click2Approve.Functions.Models;

public class WorkflowEvent
{
    public required string CorrelationId { get; set; }
    public required string EventType { get; set; }
    public required long RequestId { get; set; }
    public required string ActorEmail { get; set; }
    // Author of the approval request; null for events published before this field existed.
    public string? RequesterEmail { get; set; }
    public DateTime OccurredAtUtc { get; set; }
    public string? PayloadJson { get; set; }
}
