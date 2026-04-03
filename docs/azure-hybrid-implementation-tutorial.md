# Click2Approve Hybrid Serverless Implementation Tutorial (Azure)

This guide implements the Case Study 1 target architecture from your thesis:

- Keep React SPA and main ASP.NET Core API
- Move asynchronous/event-driven work to Azure Functions
- Use Azure Service Bus queues for decoupling
- Replace local file storage with Azure Blob Storage
- Store secrets in Key Vault

## 1. Repository and Branch Strategy

This repository is intentionally split into two branches:

- `original`: clean baseline application (no thesis files)
- `serverless-solution`: hybrid Azure implementation

Suggested remote setup:

```powershell
git remote add origin <your-new-repo-url>
git push -u origin original
git push -u origin serverless-solution
```

## 2. Azure Architecture

Target services:

- Resource Group: `rg-click2approve-<env>`
- Azure Service Bus namespace with queues:
  - `approval-notifications`
  - `workflow-events`
- Azure Functions (.NET 8 isolated worker)
- Azure Storage Account:
  - Function runtime storage
  - Blob container `user-files`
- Azure Key Vault
- App Service (existing API deployment target)
- Static Web Apps (existing UI deployment target)
- Optional: Azure SQL Serverless (if migrating from MySQL)

## 3. Prerequisites

Required tools:

- Azure CLI 2.60+
- .NET SDK 8.0+ and 10.0+
- Azure Functions Core Tools 4.x
- Node.js 20+ (frontend)
- Docker Desktop (optional local parity)

Login and subscription selection:

```powershell
az login
az account set --subscription "<subscription-name-or-id>"
```

## 4. Provision Infrastructure

Use either CLI script or Bicep template from `infra/`.

### Option A: CLI provisioning

```powershell
pwsh ./infra/cli/provision.ps1 -EnvironmentName dev -Location westeurope
```

### Option B: Bicep deployment

```powershell
az deployment group create \
  --resource-group rg-click2approve-dev \
  --template-file ./infra/bicep/main.bicep \
  --parameters ./infra/bicep/main.parameters.json
```

## 5. Create and Configure Function App

### 5.1 Create Functions project

Project is already scaffolded in:

- `functions/Click2Approve.Functions`

Run locally:

```powershell
cd functions/Click2Approve.Functions
dotnet restore
func start
```

### 5.2 Required app settings

Set these on Function App (or in local.settings.json for local run):

- `ServiceBusConnection`
- `Storage__BlobConnectionString` (or managed identity endpoint flow)
- `Storage__ContainerName` = `user-files`
- `Email__ConnectionString` (Azure Communication Services)
- `Email__FromAddress`
- `ConnectionStrings__Default` (same DB as API for reminder/cleanup)

Recommended in Azure: move secrets to Key Vault and reference them from app settings.

## 6. API Changes (Hybrid Integration)

The API remains the synchronous source of truth. Only side effects are decoupled.

### 6.1 Publish messages instead of direct side effects

In approval flow service methods:

- On request submitted: publish to `workflow-events` and `approval-notifications`
- On task completed: publish workflow event
- On request deleted: publish workflow event and notifications

Message contract fields (minimum):

- `eventType`
- `correlationId`
- `occurredAtUtc`
- `requestId`
- `actorEmail`
- `payload` (JSON object)

### 6.2 Reliability settings

Queue settings:

- maxDeliveryCount: 5
- dead-lettering on expiration: enabled
- lock duration: 30 seconds

## 7. Function Components

### 7.1 NotificationFunction (Service Bus trigger)

Input queue: `approval-notifications`

Responsibilities:

- Deserialize `NotificationMessage`
- Send email via Azure Communication Services
- Log correlation ID
- Throw on transient errors so Service Bus retries

### 7.2 WorkflowEventFunction (Service Bus trigger)

Input queue: `workflow-events`

Responsibilities:

- Route by event type
- Execute side effects (audit, derived updates)
- Optionally enqueue follow-up notifications
- Ensure idempotency by correlation ID

### 7.3 ReminderFunction (Timer trigger)

Schedule example: `0 0 8 * * *` (08:00 UTC daily)

Responsibilities:

- Query pending approval tasks near deadline
- Enqueue reminder notifications to `approval-notifications`

### 7.4 CleanupFunction (Timer trigger)

Schedule example: `0 0 2 * * 0` (Sunday 02:00 UTC)

Responsibilities:

- Mark stale requests expired
- Optionally soft-delete files in blob storage

## 8. Blob Storage Migration

Current abstraction already exists:

- `IStoreService`

Migration approach:

1. Add Blob-based implementation of `IStoreService`
2. Keep path format `{userId}/{fileId}/{fileName}`
3. Enable soft delete on storage account
4. Switch DI registration by config flag

Role assignments for managed identity:

- API App Service identity: `Storage Blob Data Contributor`
- Function App identity: `Storage Blob Data Contributor`

## 9. Identity and Secrets

Recommended security model:

- Keep current ASP.NET Identity in API for now
- Use managed identity for API and Functions
- Store secrets in Key Vault:
  - Service Bus connection (if not MI)
  - Email service keys
  - DB connection string

Optional next step:

- Migrate identity to Azure AD B2C / Entra External ID and front API with APIM

## 10. Deployment Order

1. Provision infrastructure
2. Deploy API (App Service)
3. Deploy Functions
4. Deploy UI (Static Web Apps)
5. Configure app settings + Key Vault references
6. Run smoke tests

## 11. Smoke Test Checklist

1. Upload file works through API
2. Approval request submission returns quickly
3. Message appears in `workflow-events`
4. Notification function receives and sends email
5. Dead-letter queue remains empty under normal operation
6. Reminder function enqueues at schedule time
7. Blob upload/download/delete works end-to-end

## 12. Cost and Operations Notes

- Consumption plan can cold start; acceptable for async flows
- Keep synchronous user-critical API on App Service
- Add Application Insights to API + Functions
- Use correlation IDs in logs and messages for tracing

## 13. Suggested CI/CD

- Branch protection for `original` and `serverless-solution`
- Separate pipeline stages:
  - build-api
  - build-functions
  - build-ui
  - deploy-dev
  - integration-tests

## 14. Thesis Traceability Mapping

This implementation maps directly to the 5-step framework in your thesis:

1. Identify components: API, notifications, workflow events, scheduled jobs, file storage
2. Assess suitability: migrate async/time-driven/storage, keep core synchronous API
3. Select patterns: queue-based decoupling, retries, DLQ, function chaining
4. Refine in Azure: Service Bus + Functions + Blob + Key Vault
5. Implement hybrid solution: this branch and artifacts
