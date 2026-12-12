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

        // Retry with back-off for the Service Bus-triggered functions (section Reliability:RetryBackoff).
        var retrySection = configuration.GetSection(RetryBackoffOptions.SectionName);
        services.Configure<RetryBackoffOptions>(retrySection);
        services.AddSingleton<RetryScheduler>();
        var backoffEnabled = retrySection.Get<RetryBackoffOptions>()?.Enabled ?? new RetryBackoffOptions().Enabled;

        // Use Azure Communication Services when configured; otherwise fall back to a logging sender
        // (mirrors the stub fallback in the API) so a missing setting does not break every invocation.
        var emailConnectionString = configuration["Email:ConnectionString"];
        if (!string.IsNullOrEmpty(emailConnectionString))
        {
            // Retries in one layer only: with message-level back-off, the e-mail SDK does not retry by
            // itself (Email:MaxRetries defaults to 0), otherwise every delivery attempt would multiply into
            // several provider calls. Without back-off, the SDK keeps its default policy (3 retries).
            var emailOptions = new EmailClientOptions();
            var sdkMaxRetries = configuration.GetValue<int?>("Email:MaxRetries") ?? (backoffEnabled ? 0 : null);
            if (sdkMaxRetries is not null)
            {
                emailOptions.Retry.MaxRetries = sdkMaxRetries.Value;
            }
            services.AddSingleton(new EmailClient(emailConnectionString, emailOptions));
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
