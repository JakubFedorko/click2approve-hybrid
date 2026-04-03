using Azure.Communication.Email;
using Azure.Messaging.ServiceBus;
using Click2Approve.Functions.Services;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;

var host = new HostBuilder()
    .ConfigureFunctionsWorkerDefaults()
    .ConfigureAppConfiguration((context, config) =>
    {
        config.AddJsonFile("local.settings.json", optional: true, reloadOnChange: true);
        config.AddEnvironmentVariables();
    })
    .ConfigureServices((context, services) =>
    {
        var configuration = context.Configuration;
        services.AddSingleton(new ServiceBusClient(configuration["ServiceBusConnection"]));
        services.AddSingleton(new EmailClient(configuration["Email:ConnectionString"]));
        services.AddSingleton<IEmailSender, AzureCommunicationEmailSender>();
    })
    .Build();

await host.RunAsync();
