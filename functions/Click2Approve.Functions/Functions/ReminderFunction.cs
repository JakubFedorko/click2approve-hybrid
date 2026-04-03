using Microsoft.Azure.Functions.Worker;
using Microsoft.Extensions.Logging;

namespace Click2Approve.Functions.Functions;

public class ReminderFunction(ILogger<ReminderFunction> logger)
{
    private readonly ILogger<ReminderFunction> _logger = logger;

    [Function("SendReminders")]
    public Task Run([TimerTrigger("0 0 8 * * *")] TimerInfo timerInfo)
    {
        _logger.LogInformation("Reminder timer fired at {UtcNow}", DateTime.UtcNow);

        // TODO: Query pending approval tasks near deadline and enqueue reminder notifications.
        return Task.CompletedTask;
    }
}
