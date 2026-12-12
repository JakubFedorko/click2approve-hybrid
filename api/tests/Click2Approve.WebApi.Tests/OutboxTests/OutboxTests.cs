using System.Collections.Concurrent;
using Click2Approve.WebApi.Models;
using Click2Approve.WebApi.Models.DTOs;
using Click2Approve.WebApi.Persistence;
using Click2Approve.WebApi.Services.Outbox;
using Click2Approve.WebApi.Services.ServiceBusPublisher;
using Click2Approve.WebApi.Tests.Extensions;
using Click2Approve.WebApi.Tests.Models;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;

namespace Click2Approve.WebApi.Tests.OutboxTests;

/// <summary>
/// Tests the transactional outbox: messages are stored with the business change and sent by the relay.
/// </summary>
public class OutboxTests
{
    private static readonly Credentials Author = new() { Email = "author@OutboxTests.com", Password = "ZAQ12wsx!" };

    [Fact]
    public async Task Submit_WithOutboxEnabled_StoresMessagesWithRequestAndRelaySendsEachOnce()
    {
        var transport = new RecordingTransport();
        await using var factory = CreateFactory(outboxEnabled: true, transport);
        var client = factory.CreateClient();
        await SubmitAsync(client, ["approver1@OutboxTests.com", "approver2@OutboxTests.com"]);

        // The request and its three messages (two notifications, one workflow event) were committed together.
        using (var scope = factory.Services.CreateScope())
        {
            var db = scope.ServiceProvider.GetRequiredService<ApiDbContext>();
            var requestId = (await db.ApprovalRequests.SingleAsync()).Id;
            var stored = await db.OutboxMessages.OrderBy(m => m.Id).ToListAsync();
            Assert.Equal(3, stored.Count);
            Assert.All(stored, m => Assert.Null(m.SentAtUtc));
            Assert.Equal(2, stored.Count(m => m.QueueName == ServiceBusMessages.NotificationQueue));
            Assert.Contains(stored, m => m.QueueName == ServiceBusMessages.WorkflowEventQueue && m.MessageId == $"{requestId}-submitted");
        }
        Assert.Empty(transport.Sent);

        // The relay sends every message once and marks it as sent; a second pass finds nothing.
        var relay = factory.Services.GetRequiredService<OutboxRelay>();
        Assert.Equal(3, await relay.DispatchBatchAsync(CancellationToken.None));
        Assert.Equal(0, await relay.DispatchBatchAsync(CancellationToken.None));
        Assert.Equal(3, transport.Sent.Count);
        Assert.Equal(3, transport.Sent.Select(s => s.MessageId).Distinct().Count());
        using (var scope = factory.Services.CreateScope())
        {
            var db = scope.ServiceProvider.GetRequiredService<ApiDbContext>();
            Assert.All(await db.OutboxMessages.ToListAsync(), m => Assert.NotNull(m.SentAtUtc));
        }
    }

    [Fact]
    public async Task Submit_WithOutboxDisabled_PublishesDirectlyAndStoresNothing()
    {
        var transport = new RecordingTransport();
        await using var factory = CreateFactory(outboxEnabled: false, transport);
        var client = factory.CreateClient();
        await SubmitAsync(client, ["approver@OutboxTests.com"]);

        using var scope = factory.Services.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<ApiDbContext>();
        Assert.Equal(1, await db.ApprovalRequests.CountAsync());
        Assert.Empty(await db.OutboxMessages.ToListAsync());
        Assert.Empty(transport.Sent);
    }

    private static WebApplicationFactory<Program> CreateFactory(bool outboxEnabled, RecordingTransport transport)
    {
        return new CustomWebApplicationFactory<Program>().WithWebHostBuilder(builder =>
        {
            builder.ConfigureAppConfiguration((_, config) => config.AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Reliability:Outbox:Enabled"] = outboxEnabled ? "true" : "false",
                // The test drives the relay itself, so no background thread shares the SQLite connection.
                ["Reliability:Outbox:RelayEnabled"] = "false"
            }));
            builder.ConfigureTestServices(services =>
            {
                services.RemoveAll<IOutboxTransport>();
                services.AddSingleton<IOutboxTransport>(transport);
            });
        });
    }

    private static async Task SubmitAsync(HttpClient client, List<string> approvers)
    {
        await client.RegisterAsync(Author, CancellationToken.None);
        var login = await client.LogInAsync(Author, CancellationToken.None);
        var files = await client.UploadTextFilesAsync(login.AccessToken,
            new Dictionary<string, string> { { "document.txt", "content" } },
            CancellationToken.None);
        await client.SubmitApprovalRequestAsync(login.AccessToken, new ApprovalRequestSubmitDto
        {
            UserFileIds = [files[0].Id],
            Emails = approvers
        }, CancellationToken.None);
    }

    private sealed class RecordingTransport : IOutboxTransport
    {
        public ConcurrentQueue<(string Queue, string MessageId)> Sent { get; } = new();

        public Task SendAsync(string queueName, IReadOnlyList<OutboxMessage> messages, CancellationToken cancellationToken)
        {
            foreach (var message in messages)
            {
                Sent.Enqueue((queueName, message.MessageId));
            }
            return Task.CompletedTask;
        }
    }
}
