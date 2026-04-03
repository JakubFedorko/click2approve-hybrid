using Microsoft.Azure.Functions.Worker;
using Microsoft.Extensions.Logging;

namespace Click2Approve.Functions.Functions;

public class CleanupFunction(ILogger<CleanupFunction> logger)
{
    private readonly ILogger<CleanupFunction> _logger = logger;

    [Function("CleanupExpiredRequests")]
    public Task Run([TimerTrigger("0 0 2 * * 0")] TimerInfo timerInfo)
    {
        _logger.LogInformation("Cleanup timer fired at {UtcNow}", DateTime.UtcNow);

        // TODO: Mark stale requests as expired and optionally soft-delete related blobs.
        return Task.CompletedTask;
    }
}
