using Click2Approve.Functions.Models;

namespace Click2Approve.Functions.Services;

/// <summary>
/// Enqueues notification messages on the approval-notifications queue.
/// </summary>
public interface INotificationPublisher
{
    Task PublishAsync(NotificationMessage notification, CancellationToken cancellationToken);
}
