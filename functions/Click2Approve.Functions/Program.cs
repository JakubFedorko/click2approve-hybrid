using Azure.Communication.Email;
using Azure.Messaging.ServiceBus;
using Click2Approve.Functions.Models;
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
        services.AddSingleton(_ => new ServiceBusClient(configuration["ServiceBusConnection"]));
        services.AddSingleton<INotificationPublisher, ServiceBusNotificationPublisher>();

        // Use Azure Communication Services when configured; otherwise fall back to a logging sender
        // (mirrors the stub fallback in the API) so a missing setting does not break every invocation.
        var emailConnectionString = configuration["Email:ConnectionString"];
        if (!string.IsNullOrEmpty(emailConnectionString))
        {
            services.AddSingleton(new EmailClient(emailConnectionString));
            services.AddSingleton<IEmailSender, AzureCommunicationEmailSender>();
        }
        else
        {
            services.AddSingleton<IEmailSender, LoggingEmailSender>();
        }

        services.AddSingleton(new DatabaseSettings(configuration.GetConnectionString("Default") ?? string.Empty));
    })
    .Build();

await host.RunAsync();
