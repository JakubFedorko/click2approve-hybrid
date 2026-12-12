namespace Click2Approve.WebApi.Services.Outbox;

/// <summary>
/// Wakes the relay right after a commit that stored outbox messages, so that messages do not wait
/// for the next polling interval. Several signals before the relay wakes up collapse into one.
/// </summary>
public sealed class OutboxSignal
{
    private readonly SemaphoreSlim _semaphore = new(0, 1);

    public void Notify()
    {
        if (_semaphore.CurrentCount > 0)
        {
            return;
        }
        try
        {
            _semaphore.Release();
        }
        catch (SemaphoreFullException)
        {
            // Another thread signaled at the same moment; one signal is enough.
        }
    }

    /// <summary>
    /// Waits until a signal arrives or the timeout elapses.
    /// </summary>
    public Task<bool> WaitAsync(TimeSpan timeout, CancellationToken cancellationToken)
    {
        return _semaphore.WaitAsync(timeout, cancellationToken);
    }
}
