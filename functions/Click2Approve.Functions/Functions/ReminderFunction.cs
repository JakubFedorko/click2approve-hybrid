using Click2Approve.Functions.Models;
using Click2Approve.Functions.Services;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Extensions.Logging;
using MySqlConnector;

namespace Click2Approve.Functions.Functions;

public class ReminderFunction(INotificationPublisher notificationPublisher, DatabaseSettings databaseSettings, ILogger<ReminderFunction> logger)
{
    private readonly INotificationPublisher _notificationPublisher = notificationPublisher;
    private readonly DatabaseSettings _databaseSettings = databaseSettings;
    private readonly ILogger<ReminderFunction> _logger = logger;

    // Timer triggers are covered by the runtime's retry policies: a failed run (for example, the database
    // is briefly unavailable) is repeated with growing delays. Reminders keep their deterministic
    // correlation IDs, so a repeated run does not send a second copy (duplicate detection).
    [Function("SendReminders")]
    [ExponentialBackoffRetry(3, "00:00:30", "00:05:00")]
    public async Task Run([TimerTrigger("0 0 8 * * *")] TimerInfo timerInfo, FunctionContext context)
    {
        _logger.LogInformation("Reminder timer fired at {UtcNow}", DateTime.UtcNow);
        if (!_databaseSettings.IsConfigured)
        {
            _logger.LogWarning("ConnectionStrings:Default not configured; reminders skipped.");
            return;
        }

        var pendingTasks = new List<(long TaskId, string Approver, long RequestId, DateTime? ApproveBy)>();

        await using var connection = new MySqlConnection(_databaseSettings.ConnectionString);
        await connection.OpenAsync();

        await using var command = connection.CreateCommand();
        command.CommandText = @"
            SELECT t.Id, t.Approver, t.ApprovalRequestId, r.ApproveBy
            FROM ApprovalRequestTasks t
            INNER JOIN ApprovalRequests r ON t.ApprovalRequestId = r.Id
            WHERE t.Status = 0
              AND r.ApproveBy IS NOT NULL
              AND r.ApproveBy <= @deadline";
        command.Parameters.AddWithValue("@deadline", DateTime.UtcNow.AddDays(1));

        await using var reader = await command.ExecuteReaderAsync();
        while (await reader.ReadAsync())
        {
            pendingTasks.Add((
                reader.GetInt64(0),
                reader.GetString(1),
                reader.GetInt64(2),
                reader.IsDBNull(3) ? null : reader.GetDateTime(3)));
        }

        _logger.LogInformation("Found {Count} pending tasks nearing deadline", pendingTasks.Count);

        foreach (var task in pendingTasks)
        {
            var notification = new NotificationMessage
            {
                CorrelationId = $"reminder-{task.TaskId}-{DateTime.UtcNow:yyyyMMdd}",
                RecipientEmail = task.Approver.ToLower(),
                Subject = $"Reminder: Pending approval request #{task.RequestId}",
                HtmlBody = $"<div style=\"font-family: Arial, sans-serif; font-size: 14px;\">" +
                           $"<p>You have a pending approval task for request #{task.RequestId}.</p>" +
                           $"<p>The deadline is {task.ApproveBy:yyyy-MM-dd HH:mm} UTC. Please review it soon.</p></div>"
            };
            await _notificationPublisher.PublishAsync(notification, context.CancellationToken);
        }

        _logger.LogInformation("Enqueued {Count} reminder notifications", pendingTasks.Count);
    }
}
