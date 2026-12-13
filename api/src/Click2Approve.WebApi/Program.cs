using System.Text.Json.Serialization;
using Azure.Storage.Blobs;
using Click2Approve.WebApi.Extensions;
using Click2Approve.WebApi.Middlewares;
using Click2Approve.WebApi.Models;
using Click2Approve.WebApi.Persistence;
using Click2Approve.WebApi.Services.ApprovalRequestService;
using Click2Approve.WebApi.Services.AuditLogService;
using Click2Approve.WebApi.Services.Outbox;
using Click2Approve.WebApi.Services.StoreService;
using Click2Approve.WebApi.Services.UserFileService;
using Hangfire;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Options;

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddControllers()
    .AddJsonOptions(options =>
    {
        options.JsonSerializerOptions.ReferenceHandler = ReferenceHandler.IgnoreCycles;
    });
builder.Services.AddCors();
// ServerVersion.AutoDetect opens a database connection; inside the options action it would run for every
// DbContext, i.e. on every request. Detect the server version once per process instead.
ServerVersion? mySqlServerVersion = null;
builder.Services.AddDbContext<ApiDbContext>(options =>
{
    var connectionString = builder.Configuration.GetConnectionString("Default");
    mySqlServerVersion ??= ServerVersion.AutoDetect(connectionString);
    options.UseMySql(connectionString, mySqlServerVersion);
});
// Use AddEmailServices() instead of AddAzureEmailServices() to switch to the SmtpEmailService implementation.
builder.Services.AddAzureEmailServices(builder.Configuration);
builder.Services.AddEndpointsApiExplorer();
builder.Services.AddHangfireServices(builder.Configuration);
builder.Services.AddHttpClient();
builder.Services.AddIdentityServices(builder.Configuration);
builder.Services.AddSwagger();

builder.Services.AddScoped<IAuditLogService, AuditLogService>();
builder.Services.AddScoped<IUserFileService, UserFileService>();
builder.Services.AddScoped<IApprovalRequestService, ApprovalRequestService>();

// Use BlobStoreService when BlobStorage is configured; otherwise fall back to local filesystem.
var blobConnectionString = builder.Configuration["BlobStorage:ConnectionString"];
if (!string.IsNullOrEmpty(blobConnectionString))
{
    var containerName = builder.Configuration["BlobStorage:ContainerName"] ?? "user-files";
    builder.Services.AddSingleton(new BlobContainerClient(blobConnectionString, containerName));
    builder.Services.AddScoped<IStoreService, BlobStoreService>();
}
else
{
    builder.Services.AddScoped<IStoreService, StoreService>();
}

// Transactional outbox or direct publishing, see Reliability:Outbox in appsettings.json.
builder.Services.AddPublishingServices(builder.Configuration);

var app = builder.Build();

// Ensure the database is created. If the database already exists, this will do nothing.
// Changes to the database schema should be handled via EF Core migrations.
using (var scope = app.Services.CreateScope())
{
    var db = scope.ServiceProvider.GetRequiredService<ApiDbContext>();
    db.Database.EnsureCreated();
    if (app.Services.GetRequiredService<IOptions<OutboxOptions>>().Value.Enabled)
    {
        OutboxSchema.EnsureTable(db);
    }
}

var allowedOrigins = builder.Configuration.GetSection("AllowedOrigins").Get<string[]>();
if (allowedOrigins is not null && allowedOrigins.Length > 0)
{
    app.UseCors(policy => policy.AllowAnyHeader()
        .AllowAnyMethod()
        .WithOrigins(allowedOrigins));
}

if (app.Environment.IsDevelopment())
{
    app.UseSwagger();
    app.UseSwaggerUI();
    app.UseHangfireDashboard();
}

app.UseMiddleware<ExceptionHandlingMiddleware>();
app.UseAuthentication();
app.UseAuthorization();
app.MapControllers();
app.MapGroup("/api/account").MapIdentityApi<AppUser>();

app.Run();
