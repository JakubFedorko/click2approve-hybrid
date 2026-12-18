// Small helper for the outage experiment: counts active and dead-lettered messages of a queue, and
// replays dead-lettered messages back into the queue (what an operator would do after an outage).
//
//   sbtools count  <queue>   -> {"queue":"...","active":N,"deadLettered":M}
//   sbtools replay <queue>   -> {"queue":"...","replayed":N}
//
// The connection string comes from SB_CONNECTION.
using Azure.Messaging.ServiceBus;

var connection = Environment.GetEnvironmentVariable("SB_CONNECTION");
if (string.IsNullOrEmpty(connection) || args.Length != 2)
{
    Console.Error.WriteLine("usage: SB_CONNECTION=... sbtools count|replay <queue>");
    return 2;
}

var (command, queue) = (args[0], args[1]);
await using var client = new ServiceBusClient(connection);

switch (command)
{
    case "count":
        var active = await CountAsync(client, queue, SubQueue.None);
        var deadLettered = await CountAsync(client, queue, SubQueue.DeadLetter);
        Console.WriteLine($"{{\"queue\":\"{queue}\",\"active\":{active},\"deadLettered\":{deadLettered}}}");
        return 0;
    case "replay":
        var replayed = await ReplayAsync(client, queue);
        Console.WriteLine($"{{\"queue\":\"{queue}\",\"replayed\":{replayed}}}");
        return 0;
    default:
        Console.Error.WriteLine($"unknown command '{command}'");
        return 2;
}

static async Task<int> CountAsync(ServiceBusClient client, string queue, SubQueue subQueue)
{
    await using var receiver = client.CreateReceiver(queue, new ServiceBusReceiverOptions { SubQueue = subQueue });
    var count = 0;
    long? fromSequenceNumber = null;
    while (true)
    {
        var batch = await receiver.PeekMessagesAsync(250, fromSequenceNumber);
        if (batch.Count == 0)
        {
            return count;
        }
        count += batch.Count;
        fromSequenceNumber = batch[^1].SequenceNumber + 1;
    }
}

// Each replayed copy gets a new MessageId: with duplicate detection enabled, re-sending the original
// ID inside the detection window would be dropped silently by the broker.
static async Task<int> ReplayAsync(ServiceBusClient client, string queue)
{
    await using var receiver = client.CreateReceiver(queue, new ServiceBusReceiverOptions { SubQueue = SubQueue.DeadLetter });
    await using var sender = client.CreateSender(queue);
    var replayed = 0;
    while (true)
    {
        var batch = await receiver.ReceiveMessagesAsync(100, TimeSpan.FromSeconds(3));
        if (batch.Count == 0)
        {
            return replayed;
        }
        foreach (var message in batch)
        {
            await sender.SendMessageAsync(new ServiceBusMessage(message) { MessageId = $"replay-{Guid.NewGuid():N}" });
            await receiver.CompleteMessageAsync(message);
            replayed++;
        }
    }
}
