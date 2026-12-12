using Click2Approve.Functions.Models;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Extensions.Logging;
using MySqlConnector;

namespace Click2Approve.Functions.Functions;

public class CleanupFunction(DatabaseSettings databaseSettings, ILogger<CleanupFunction> logger)
{
    private readonly DatabaseSettings _databaseSettings = databaseSettings;
    private readonly ILogger<CleanupFunction> _logger = logger;

    // Runtime retry policy for timer triggers; the UPDATE statements are idempotent, so a repeated run is safe.
    [Function("CleanupExpiredRequests")]
    [ExponentialBackoffRetry(3, "00:00:30", "00:05:00")]
    public async Task Run([TimerTrigger("0 0 2 * * 0")] TimerInfo timerInfo)
    {
        _logger.LogInformation("Cleanup timer fired at {UtcNow}", DateTime.UtcNow);
        if (!_databaseSettings.IsConfigured)
        {
            _logger.LogWarning("ConnectionStrings:Default not configured; cleanup skipped.");
            return;
        }

        await using var connection = new MySqlConnection(_databaseSettings.ConnectionString);
        await connection.OpenAsync();

        // Mark expired approval requests (past deadline and still submitted) as rejected.
        await using var command = connection.CreateCommand();
        command.CommandText = @"
            UPDATE ApprovalRequests
            SET Status = 2
            WHERE Status = 0
              AND ApproveBy IS NOT NULL
              AND ApproveBy < @now";
        command.Parameters.AddWithValue("@now", DateTime.UtcNow);

        var affected = await command.ExecuteNonQueryAsync();
        _logger.LogInformation("Marked {Count} expired approval requests as rejected", affected);

        // Also mark their pending tasks as rejected.
        await using var taskCommand = connection.CreateCommand();
        taskCommand.CommandText = @"
            UPDATE ApprovalRequestTasks t
            INNER JOIN ApprovalRequests r ON t.ApprovalRequestId = r.Id
            SET t.Status = 2, t.Completed = @now
            WHERE t.Status = 0
              AND r.ApproveBy IS NOT NULL
              AND r.ApproveBy < @now2";
        taskCommand.Parameters.AddWithValue("@now", DateTime.UtcNow);
        taskCommand.Parameters.AddWithValue("@now2", DateTime.UtcNow);

        var tasksAffected = await taskCommand.ExecuteNonQueryAsync();
        _logger.LogInformation("Marked {Count} expired tasks as rejected", tasksAffected);
    }
}
