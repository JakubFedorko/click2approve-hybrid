using System.ComponentModel.DataAnnotations;

namespace Click2Approve.WebApi.Models;

/// <summary>
/// A message waiting in the transactional outbox. It is written in the same database transaction as
/// the change that caused it, so the change and the message are either both stored or both discarded.
/// The outbox relay later sends it to Service Bus and sets <see cref="SentAtUtc"/>.
/// </summary>
public class OutboxMessage
{
    public long Id { get; set; }

    /// <summary>
    /// The Service Bus queue the message is sent to.
    /// </summary>
    [MaxLength(100)]
    public required string QueueName { get; set; }

    /// <summary>
    /// Deterministic message ID derived from the correlation ID. If the relay sends a message twice
    /// (for example, after a crash between sending and marking it as sent), the duplicate detection
    /// of the queue drops the second copy.
    /// </summary>
    [MaxLength(128)]
    public required string MessageId { get; set; }

    public required string CorrelationId { get; set; }

    /// <summary>
    /// The JSON body, identical to what direct publishing sends.
    /// </summary>
    public required string Body { get; set; }

    public DateTime CreatedAtUtc { get; set; }

    /// <summary>
    /// Null until the relay has sent the message.
    /// </summary>
    public DateTime? SentAtUtc { get; set; }
}
