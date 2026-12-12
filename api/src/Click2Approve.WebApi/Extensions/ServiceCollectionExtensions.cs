using System.Net;
using System.Net.Mail;
using Azure.Core;
using Azure.Messaging.ServiceBus;
using Click2Approve.WebApi.Models;
using Click2Approve.WebApi.Persistence;
using Click2Approve.WebApi.Services.EmailService;
using Click2Approve.WebApi.Services.Outbox;
using Click2Approve.WebApi.Services.ServiceBusPublisher;
using FluentEmail.Core.Interfaces;
using FluentEmail.Smtp;
using Hangfire;
using Hangfire.MemoryStorage;
using Microsoft.AspNetCore.Authentication.BearerToken;
using Microsoft.AspNetCore.Identity;
using Microsoft.Extensions.Azure;
using Microsoft.Extensions.Options;
using Microsoft.OpenApi;
using DirectServiceBusPublisher = Click2Approve.WebApi.Services.ServiceBusPublisher.ServiceBusPublisher;

namespace Click2Approve.WebApi.Extensions;

/// <summary>
/// Extends IServiceCollection interface.
/// </summary>
public static class ServiceCollectionExtensions
{
    /// <summary>
    /// Adds the publishing of notifications and workflow events (configuration section Reliability:Outbox).
    /// Enabled = true: transactional outbox, i.e. the messages are committed with the data and the relay
    /// sends them. Enabled = false: direct publishing inside the request (first iteration).
    /// Without ServiceBusConnection, the stub publisher or the logging transport replaces Service Bus.
    /// </summary>
    public static IServiceCollection AddPublishingServices(this IServiceCollection services, IConfiguration configuration)
    {
        var serviceBusConnectionString = configuration["ServiceBusConnection"];
        var serviceBusConfigured = !string.IsNullOrEmpty(serviceBusConnectionString);
        if (serviceBusConfigured)
        {
            // Created by the container, which disposes it, and with it every sender, when the application stops.
            services.AddSingleton(_ => new ServiceBusClient(serviceBusConnectionString));
            services.AddSingleton<DirectServiceBusPublisher>();
            services.AddSingleton<IOutboxTransport, ServiceBusOutboxTransport>();
        }
        else
        {
            services.AddSingleton<ServiceBusPublisherStub>();
            services.AddSingleton<IOutboxTransport, LoggingOutboxTransport>();
        }
        services.Configure<OutboxOptions>(configuration.GetSection(OutboxOptions.SectionName));
        services.AddSingleton<OutboxSignal>();
        services.AddScoped<OutboxPublisher>();
        // Chosen per request from the options, so configuration overrides (tests) apply. A scope disposes every
        // disposable object that its factory returns, so the singleton publishers must not be disposable.
        services.AddScoped<IServiceBusPublisher>(provider =>
            provider.GetRequiredService<IOptions<OutboxOptions>>().Value.Enabled
                ? provider.GetRequiredService<OutboxPublisher>()
                : serviceBusConfigured
                    ? provider.GetRequiredService<DirectServiceBusPublisher>()
                    : provider.GetRequiredService<ServiceBusPublisherStub>());
        // The relay is registered always and returns at once when the outbox or the relay is disabled.
        services.AddSingleton<OutboxRelay>();
        services.AddHostedService(provider => provider.GetRequiredService<OutboxRelay>());
        return services;
    }

    /// <summary>
    /// Adds and configures AuthN/Z services to the service collection.
    /// </summary>
    public static IServiceCollection AddIdentityServices(this IServiceCollection services, IConfiguration configuration)
    {
        services.AddAuthentication();
        services.Configure<BearerTokenOptions>(IdentityConstants.BearerScheme, options =>
        {
            options.BearerTokenExpiration = TimeSpan.FromMinutes(configuration.GetValue<int>("Authentication:BearerTokenExpirationInMinutes"));
            options.RefreshTokenExpiration = TimeSpan.FromDays(configuration.GetValue<int>("Authentication:RefreshTokenExpirationInDays"));
        });
        services.AddAuthorization();
        services.AddIdentityApiEndpoints<AppUser>(options =>
            {
                options.User.RequireUniqueEmail = true;
                options.Password.RequiredLength = configuration.GetValue<int>("Identity:Password:RequiredLength");
                options.SignIn.RequireConfirmedEmail = configuration.GetValue<bool>("Email:IsEnabled");
                options.Lockout.MaxFailedAccessAttempts = configuration.GetValue<int>("Identity:Lockout:MaxFailedAccessAttempts");
                options.Lockout.DefaultLockoutTimeSpan = TimeSpan.FromMinutes(configuration.GetValue<int>("Identity:Lockout:LockoutTimeSpanInMinutes"));
                options.Lockout.AllowedForNewUsers = configuration.GetValue<bool>("Identity:Lockout:AllowedForNewUsers");
            })
            .AddEntityFrameworkStores<ApiDbContext>();
        return services;
    }

    /// <summary>
    /// Adds and configures Hangfire services to the service collection.
    /// </summary>
    public static IServiceCollection AddHangfireServices(this IServiceCollection services, IConfiguration configuration)
    {
        services.AddHangfire(config =>
        {
            config.UseMemoryStorage()
                .WithJobExpirationTimeout(TimeSpan.FromMinutes(configuration.GetValue<int>("Hangfire:JobExpirationTimeoutMin")));
        });
        services.AddHangfireServer();
        return services;
    }

    /// <summary>
    /// Adds and configures Email services to the service collection.
    /// </summary>
    public static IServiceCollection AddEmailServices(this IServiceCollection services, IConfiguration configuration)
    {
        var emailSettings = configuration.GetSection("Email");
        var emailServiceIsEnabled = emailSettings.GetValue<bool>("IsEnabled");
        if (!emailServiceIsEnabled)
        {
            services.AddTransient<IEmailService, EmailServiceStub>();
        }
        else
        {
            var fromEmailAddress = emailSettings["FromEmailAddress"];
            var host = emailSettings["Host"];
            var port = emailSettings.GetValue<int>("Port");
            services.AddFluentEmail(fromEmailAddress);
            var username = emailSettings["Username"];
            var password = emailSettings["Password"];
            services.AddTransient<ISender>(x =>
                new SmtpSender(new SmtpClient(host, port)
                {
                    EnableSsl = true,
                    Credentials = new NetworkCredential
                    {
                        UserName = username,
                        Password = password
                    }
                }));
            services.AddTransient<IEmailService, EmailService>();
        }
        services.AddTransient<IEmailSender<AppUser>, IdentityEmailService>();
        return services;
    }

    /// <summary>
    /// Adds and configures Azure Email services to the service collection.
    /// </summary>
    public static IServiceCollection AddAzureEmailServices(this IServiceCollection services, IConfiguration configuration)
    {
        if (!configuration.GetSection("Email").GetValue<bool>("IsEnabled"))
        {
            services.AddSingleton<IEmailService, EmailServiceStub>();
        }
        else
        {
            var settings = configuration.GetSection("AzureEmailCommunication");
            var connectionString = settings.GetValue<string>("ConnectionString");
            var retryDelaySeconds = settings.GetValue<int>("RetryDelaySeconds");
            var maxRetryAttempts = settings.GetValue<int>("MaxRetryAttempts");
            services.AddAzureClients(clientBuilder =>
            {
                clientBuilder.AddEmailClient(connectionString)
                    .ConfigureOptions(options =>
                    {
                        options.Retry.Mode = RetryMode.Fixed;
                        options.Retry.Delay = TimeSpan.FromSeconds(retryDelaySeconds);
                        options.Retry.MaxRetries = maxRetryAttempts;
                    });
            });
            services.AddSingleton<IEmailService, AzureEmailCommunicationService>();
        }
        services.AddSingleton<IEmailSender<AppUser>, IdentityEmailService>();
        return services;
    }

    /// <summary>
    /// Adds and configures Swagger services to the service collection.
    /// </summary>
    public static IServiceCollection AddSwagger(this IServiceCollection services)
    {
        services.AddSwaggerGen(options =>
        {
            options.SwaggerDoc("v1", new OpenApiInfo
            {
                Version = "v1",
                Title = "click2approve API Specification",
            });
            options.IncludeXmlComments(Path.Combine(AppContext.BaseDirectory, "ApiSpecification.XML"));
            options.AddSecurityDefinition("bearer", new OpenApiSecurityScheme
            {
                Type = SecuritySchemeType.Http,
                Scheme = "bearer",
                BearerFormat = "JWT",
                Description = "JWT Authorization header using the Bearer scheme."
            });
            options.AddSecurityRequirement(document => new OpenApiSecurityRequirement
            {
                [new OpenApiSecuritySchemeReference("bearer", document)] = []
            });
        });
        return services;
    }
}
