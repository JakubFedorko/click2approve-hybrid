using Azure.Messaging.ServiceBus;
using Click2Approve.WebApi.Extensions;
using Click2Approve.WebApi.Services.Outbox;
using Click2Approve.WebApi.Services.ServiceBusPublisher;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using DirectServiceBusPublisher = Click2Approve.WebApi.Services.ServiceBusPublisher.ServiceBusPublisher;

namespace Click2Approve.WebApi.Tests.OutboxTests;

/// <summary>
/// Tests the registration of the publishers: which publisher a request gets, and that the shared
/// direct publisher outlives every request scope.
/// </summary>
public class PublishingServicesTests
{
    // Only switches the registration to Service Bus; the client itself is replaced by a fake, so the test
    // needs no broker and the Azure SDK writes no log events.
    private const string ServiceBusConnection =
        "Endpoint=sb://unused;SharedAccessKeyName=test;SharedAccessKey=dGVzdA==;UseDevelopmentEmulator=true;";

    [Fact]
    public async Task DirectPublisher_IsSharedAndStaysOpenAfterRequestScopesEnd()
    {
        await using var provider = BuildProvider(ServiceBusConnection, outboxEnabled: false);

        DirectServiceBusPublisher first;
        await using (var scope = provider.CreateAsyncScope())
        {
            first = Assert.IsType<DirectServiceBusPublisher>(scope.ServiceProvider.GetRequiredService<IServiceBusPublisher>());
        }
        await using (var scope = provider.CreateAsyncScope())
        {
            Assert.Same(first, scope.ServiceProvider.GetRequiredService<IServiceBusPublisher>());
        }

        // A scope disposes what its factory returns; a disposable singleton would be closed here.
        Assert.False(first.IsClosed);
    }

    [Fact]
    public async Task WithoutServiceBus_UsesTheStubPublisher()
    {
        await using var provider = BuildProvider(serviceBusConnection: null, outboxEnabled: false);
        await using var scope = provider.CreateAsyncScope();

        Assert.IsType<ServiceBusPublisherStub>(scope.ServiceProvider.GetRequiredService<IServiceBusPublisher>());
        Assert.IsType<LoggingOutboxTransport>(scope.ServiceProvider.GetRequiredService<IOutboxTransport>());
    }

    private static ServiceProvider BuildProvider(string? serviceBusConnection, bool outboxEnabled)
    {
        var configuration = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["ServiceBusConnection"] = serviceBusConnection,
                ["Reliability:Outbox:Enabled"] = outboxEnabled.ToString(),
            })
            .Build();
        var services = new ServiceCollection()
            .AddLogging()
            .AddPublishingServices(configuration);
        if (serviceBusConnection is not null)
        {
            services.AddSingleton<ServiceBusClient>(new FakeServiceBusClient());
        }
        return services.BuildServiceProvider(new ServiceProviderOptions { ValidateScopes = true });
    }

    /// <summary>Creates senders that only record whether they were closed.</summary>
    private sealed class FakeServiceBusClient : ServiceBusClient
    {
        public override ServiceBusSender CreateSender(string queueOrTopicName) => new FakeSender();
    }

    private sealed class FakeSender : ServiceBusSender
    {
        private bool _closed;

        public override bool IsClosed => _closed;

        public override Task CloseAsync(CancellationToken cancellationToken = default)
        {
            _closed = true;
            return Task.CompletedTask;
        }

        public override ValueTask DisposeAsync()
        {
            _closed = true;
            return ValueTask.CompletedTask;
        }
    }
}
