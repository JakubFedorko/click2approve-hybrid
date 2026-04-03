namespace Click2Approve.Functions.Models;

public class NotificationMessage
{
    public required string CorrelationId { get; set; }
    public required string RecipientEmail { get; set; }
    public required string Subject { get; set; }
    public required string HtmlBody { get; set; }
}
