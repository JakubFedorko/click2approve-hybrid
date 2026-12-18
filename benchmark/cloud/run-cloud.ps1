<#
.SYNOPSIS
    Cloud counterpart of ..\run.ps1: original vs. hybrid (vs. hybridrp) on identical Azure resources.

.DESCRIPTION
    Shows what the local Docker benchmark cannot: real managed services, real cold starts and scale-out
    of the Consumption-plan Functions, and what each architecture costs to run.

    Fairness
      - Both APIs run the very images the local benchmark built (c2a-bench/api-original, -api-hybrid),
        one at a time on the same App Service plan (P1v3, 2 vCPU), against the same MySQL Flexible
        Server (General Purpose, 2 vCores, MySQL 8.4); every repetition gets a fresh database.
      - The hybrid adds Service Bus Standard and the Functions (image c2a-bench/functions, deployed as a
        package to a Windows Consumption plan, as in the hybrid design).
      - The e-mail mock (unchanged handler, 150 ms per send, served with TCP_NODELAY: see
        images/email-mock/serve_nodelay.py) and k6 run in Container Instances in the same region.
        The k6 scripts are the local ones; rep.sh mirrors the realistic trial of run.ps1.
      - The clock offset between k6 and the mock is measured (clock.js) and corrected in the analysis.

    Order: original (3 reps) -> hybrid (rep 1 starts with a cold-start probe: the Functions have been
    idle since deployment) -> hybridrp (3 reps) -> extra cold-start probes after 25 min of idleness.

    Cost guards
      1. guard.bicep (deployed first): a Logic App deletes the resource group at the deadline
         (-DeadlineHours after creation), and a budget on the group deletes it at -BudgetEur actual cost.
      2. This script: no new trial after -StopNewTrialsAfterHours or once the estimate (list prices x
         time) reaches -MaxEstimatedEur; deletes the group at the end and, with -Step all, on failure.

    Steps (-Step): preflight, guard, registry, images, infra, functions, mock, legs, probes, collect,
    teardown, or all (in this order). Each step can be repeated; finished trials are skipped.
    State is kept in results\<RunId>\state.json, the database password in %LOCALAPPDATA%\c2a-cloudtest.

.EXAMPLE
    .\run-cloud.ps1 -Step preflight,guard,registry,images,infra,functions,mock
    .\run-cloud.ps1 -Step legs,probes,collect,teardown
.EXAMPLE
    .\run-cloud.ps1 -Step status
#>
[CmdletBinding()]
param(
    [string]$Subscription = $env:AZURE_SUBSCRIPTION_ID,
    [string]$ResourceGroup = 'rg-c2a-cloudtest',
    [string]$Location = 'swedencentral',
    [ValidateSet('all', 'preflight', 'guard', 'registry', 'images', 'infra', 'functions', 'mock', 'legs', 'probes', 'collect', 'teardown', 'status')]
    [string[]]$Step = @('status'),
    [ValidateSet('original', 'hybrid', 'hybridrp')]
    [string[]]$Legs = @('original', 'hybrid', 'hybridrp'),
    [int]$Reps = 3,
    [int]$Probes = 2,
    [int]$ProbeIdleMinutes = 25,
    [string]$RunId = 'cloud-final',
    [int]$DeadlineHours = 8,
    [double]$StopNewTrialsAfterHours = 5.5,
    [double]$MaxEstimatedEur = 10,
    [int]$BudgetEur = 6,
    [string]$CapacitySteps = '5,10,20,40',
    [int]$CapacitySeconds = 60,
    [switch]$KeepOnFailure,
    [switch]$Force
)
if (-not $Subscription) { throw 'Pass the Azure subscription ID with -Subscription <id> (or set AZURE_SUBSCRIPTION_ID).' }

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$cloudDir = $PSScriptRoot
$benchDir = Split-Path $cloudDir -Parent
$bicepDir = Join-Path $cloudDir 'bicep'
$buildDir = Join-Path $cloudDir 'build'
$resultsRoot = Join-Path $benchDir 'results'
$runDir = Join-Path $resultsRoot $RunId
$deployDir = Join-Path $runDir 'deploy'
$azureDir = Join-Path $runDir 'azure'
$stateFile = Join-Path $runDir 'state.json'
$secretDir = Join-Path $env:LOCALAPPDATA 'c2a-cloudtest'
$secretParams = Join-Path $secretDir "$RunId.secrets.parameters.json"
New-Item -ItemType Directory -Force -Path $runDir, $deployDir, $azureDir, $secretDir | Out-Null

$providers = @('Microsoft.Web', 'Microsoft.DBforMySQL', 'Microsoft.ServiceBus', 'Microsoft.ContainerInstance',
    'Microsoft.ContainerRegistry', 'Microsoft.Storage', 'Microsoft.Insights', 'Microsoft.OperationalInsights',
    'Microsoft.Logic', 'Microsoft.Consumption')
$localImages = [ordered]@{
    original  = 'c2a-bench/api-original:latest'
    hybrid    = 'c2a-bench/api-hybrid:latest'
    functions = 'c2a-bench/functions:latest'
}
$legIndex = @{ original = 1; hybrid = 2; hybridrp = 3; probe = 4 }

# List prices in EUR (Sweden Central, pay-as-you-go, December 2026) for the running estimate.
$price = @{
    plan_hour          = 0.1623                      # App Service P1v3 Linux
    mysql_hour         = 2 * 0.0820                  # MySQL Flexible GP Dadsv5, per vCore
    mysql_storage_hour = 64 * 0.1249 / 730           # 64 GB
    sb_hour            = 0.0123                      # Service Bus Standard base
    acr_hour           = 0.155 / 24                  # Container Registry Basic
    mock_hour          = 1 * 0.0425 + 1 * 0.0047     # ACI 1 vCPU, 1 GB
    loadgen_hour       = 2 * 0.0425 + 4 * 0.0047     # ACI 2 vCPU, 4 GB, only while a trial runs
    logs_cap_day       = 0.2 * 2.6                   # Log Analytics, worst case at the daily cap
}

# ── Helpers ──────────────────────────────────────────────────────────────────────────────────────
function Write-Step([string]$Message) { Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $Message) -ForegroundColor Cyan }
function Get-UtcNow { (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
function ConvertTo-Utc([string]$Text) { [DateTimeOffset]::Parse($Text, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime }

# Values of a dictionary set in this session or of the same object read back from state.json.
function Get-MapValues($Map) {
    if ($null -eq $Map) { return @() }
    if ($Map -is [System.Collections.IDictionary]) { return @($Map.Values) }
    return @($Map.PSObject.Properties | ForEach-Object { $_.Value })
}

function Write-Utf8([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding $false))
}
function Save-Json($Object, [string]$Path) { Write-Utf8 $Path ($Object | ConvertTo-Json -Depth 20) }

function Read-State {
    if (Test-Path $stateFile) {
        $obj = Get-Content $stateFile -Raw | ConvertFrom-Json
        $h = [ordered]@{}
        foreach ($p in $obj.PSObject.Properties) { $h[$p.Name] = $p.Value }
        return $h
    }
    return [ordered]@{
        run_id = $RunId; subscription = $Subscription; resource_group = $ResourceGroup; location = $Location
        loadgen_hours = 0.0; functions_backoff = 'false'; trials = @()
    }
}
function Save-State { Save-Json $script:state $stateFile }

# az is a .cmd wrapper: never pass &, |, <, >, ^ or % in arguments; secrets only through files.
function Invoke-Az {
    param([string[]]$Arguments, [switch]$AllowFail, [switch]$Json, [int]$Attempts = 3)
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        $previous = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $output = & az @Arguments --only-show-errors 2>&1
        $code = $LASTEXITCODE
        $ErrorActionPreference = $previous
        $stdout = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })
        $stderr = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" } |
                Where-Object { $_ -and $_ -notmatch 'cryptography|UserWarning|warnings.warn|new Bicep release' })
        if ($code -eq 0) { break }
        if ($attempt -lt $Attempts) {
            Write-Host "      az $($Arguments[0..2] -join ' ') failed (attempt $attempt): $(($stderr | Select-Object -First 2) -join ' ')" -ForegroundColor DarkYellow
            Start-Sleep -Seconds (10 * $attempt)
        }
    }
    if ($code -ne 0) {
        if ($AllowFail) { return $null }
        throw "az $($Arguments -join ' ') failed with exit code $code`n$($stderr -join "`n")"
    }
    if ($Json) {
        $text = ($stdout -join "`n").Trim()
        if ($text) { return ($text | ConvertFrom-Json) }
        return $null
    }
    return $stdout
}

function Invoke-Docker {
    param([string[]]$Arguments, [switch]$AllowFail)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $output = & docker @Arguments 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $previous
    if ($code -ne 0 -and -not $AllowFail) { throw "docker $($Arguments -join ' ') failed with exit code $code`n$($output -join "`n")" }
    return $output
}

function Write-ParamFile([string]$Path, [System.Collections.IDictionary]$Values) {
    $params = [ordered]@{}
    foreach ($k in $Values.Keys) { $params[$k] = @{ value = $Values[$k] } }
    $doc = [ordered]@{
        '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
        contentVersion = '1.0.0.0'
        parameters     = $params
    }
    Write-Utf8 $Path ($doc | ConvertTo-Json -Depth 10)
}

function Invoke-Deployment([string]$Name, [string]$Template, [System.Collections.IDictionary]$Parameters, [switch]$WithSecrets) {
    $paramFile = Join-Path $deployDir "$Name.parameters.json"
    Write-ParamFile $paramFile $Parameters
    $azArgs = @('deployment', 'group', 'create', '-g', $ResourceGroup, '-n', $Name, '-f', (Join-Path $bicepDir $Template),
        '--parameters', "@$paramFile", '-o', 'json')
    if ($WithSecrets) { $azArgs += @('--parameters', "@$secretParams") }
    $result = Invoke-Az $azArgs -Json
    return $result.properties.outputs
}

function Initialize-Secrets {
    if (Test-Path $secretParams) { return }
    $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
    $bytes = New-Object byte[] 28
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $random = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
    # Upper, lower, digit and '-' guaranteed; no ; = ' " so it is safe inside a connection string.
    Write-ParamFile $secretParams ([ordered]@{ dbAdminPassword = "C2a-$random-9x" })
    Write-Step "  database password generated (stored in $secretDir, not printed)"
}

function Get-HoursSinceCreated {
    if (-not $script:state.created_utc) { return 0.0 }
    ((Get-Date).ToUniversalTime() - (ConvertTo-Utc $script:state.created_utc)).TotalHours
}

function Get-EstimatedCost {
    $hours = Get-HoursSinceCreated
    $fixed = $price.plan_hour + $price.mysql_hour + $price.mysql_storage_hour + $price.sb_hour + $price.acr_hour + $price.mock_hour
    [math]::Round($hours * $fixed + [double]$script:state.loadgen_hours * $price.loadgen_hour + $price.logs_cap_day, 2)
}

function Test-TimeLeft([double]$ExtraHours = 0.25) {
    $hours = Get-HoursSinceCreated
    $cost = Get-EstimatedCost
    if ($hours + $ExtraHours -gt $StopNewTrialsAfterHours) {
        Write-Step ("  time guard: {0:N2} h since creation (+{1:N2} h needed) > {2} h, no new trials" -f $hours, $ExtraHours, $StopNewTrialsAfterHours)
        return $false
    }
    if ($cost -ge $MaxEstimatedEur) {
        Write-Step ("  cost guard: estimate {0:N2} EUR >= {1} EUR, no new trials" -f $cost, $MaxEstimatedEur)
        return $false
    }
    return $true
}

function Test-TrialDone([string]$Leg, [string]$Trial) {
    $file = Join-Path $runDir "$Leg\$Trial\status.json"
    if (-not (Test-Path $file)) { return $false }
    return ((Get-Content $file -Raw | ConvertFrom-Json).status -eq 'ok')
}

# Ready = the application answers (4xx for an empty login), not the front end (403 stopped, 5xx starting).
function Wait-Api([string]$BaseUrl, [int]$TimeoutSeconds = 900) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        try {
            Invoke-WebRequest -Uri "$BaseUrl/api/account/login" -Method Post -Body '{}' -ContentType 'application/json' `
                -UseBasicParsing -TimeoutSec 20 | Out-Null
            return $true
        } catch [System.Net.WebException] {
            $response = $_.Exception.Response
            if ($response) {
                $code = [int]$response.StatusCode
                if ($code -ge 400 -and $code -lt 500 -and $code -ne 403 -and $code -ne 429) { return $true }
            }
        } catch {
            Write-Verbose "readiness probe: $_"
        }
        Start-Sleep -Seconds 5
    }
    return $false
}

function Wait-Http([string]$Url, [int]$TimeoutSeconds = 300) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        try { Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 10 | Out-Null; return $true } catch { Start-Sleep -Seconds 5 }
    }
    return $false
}

function Set-FunctionsBackoff([bool]$Enabled) {
    $want = if ($Enabled) { 'true' } else { 'false' }
    if ("$($script:state.functions_backoff)" -eq $want) { return }
    Write-Step "  Functions: Reliability__RetryBackoff__Enabled=$want (host restarts)"
    # -o none: the command would otherwise print every app setting, secrets included.
    Invoke-Az @('functionapp', 'config', 'appsettings', 'set', '-g', $ResourceGroup, '-n', $script:state.infra.functionApp,
        '--settings', "Reliability__RetryBackoff__Enabled=$want", '-o', 'none') | Out-Null
    $script:state.functions_backoff = $want
    $script:state.functions_last_activity_utc = Get-UtcNow
    Save-State
    Start-Sleep -Seconds 45
}

# Points the API web app at an image, an architecture and a fresh database; returns when it answers.
function Set-Api([string]$Image, [string]$Arch, [string]$DbName, [string]$DeploymentName) {
    if ($script:state.api_site) {
        Invoke-Az @('webapp', 'stop', '-g', $ResourceGroup, '-n', $script:state.api_site, '-o', 'none') | Out-Null
    }
    $t0 = Get-Date
    $out = Invoke-Deployment $DeploymentName 'webapp.bicep' ([ordered]@{
            location = $Location; image = $Image; arch = $Arch; dbName = $DbName
        }) -WithSecrets
    $script:state.api_site = $out.name.value
    $script:state.api_host = $out.hostName.value
    $script:state.current_db = $DbName
    $script:state.current_arch = $Arch
    Save-State
    Invoke-Az @('webapp', 'start', '-g', $ResourceGroup, '-n', $script:state.api_site, '-o', 'none') | Out-Null
    $t1 = Get-Date
    if (-not (Wait-Api "https://$($script:state.api_host)" 900)) { throw "API ($Arch, $DbName) did not answer within 15 min" }
    $timing = [ordered]@{ configure_s = [math]::Round(($t1 - $t0).TotalSeconds, 1); ready_after_start_s = [math]::Round(((Get-Date) - $t1).TotalSeconds, 1) }
    Write-Step ("  API {0} ready ({1} s to configure, {2} s to answer after start)" -f $Arch, $timing.configure_s, $timing.ready_after_start_s)
    return $timing
}

function Get-StorageKey {
    ((Invoke-Az @('storage', 'account', 'keys', 'list', '-g', $ResourceGroup, '-n', $script:state.infra.storageAccount,
                '--query', '[0].value', '-o', 'tsv')) -join '').Trim()
}

function Get-TrialFiles([string]$Leg, [string]$Trial) {
    $env:AZURE_STORAGE_ACCOUNT = $script:state.infra.storageAccount
    $env:AZURE_STORAGE_KEY = Get-StorageKey
    try {
        Invoke-Az @('storage', 'file', 'download-batch', '--source', 'results', '--destination', $resultsRoot,
            '--pattern', "$RunId/$Leg/$Trial/*", '-o', 'none') | Out-Null
    } finally {
        Remove-Item Env:AZURE_STORAGE_KEY -ErrorAction SilentlyContinue
    }
}

function Invoke-Loadgen([string]$Leg, [string]$Trial, [System.Collections.IDictionary]$Environment) {
    Invoke-Az @('container', 'delete', '-g', $ResourceGroup, '-n', 'aci-c2a-loadgen', '--yes', '-o', 'none') -AllowFail -Attempts 1 | Out-Null
    $envVars = [ordered]@{
        RUN_ID = $RunId; LEG = $Leg; TRIAL = $Trial
        BASE_URL = "https://$($script:state.api_host)"; MOCK_URL = "http://$($script:state.mock_fqdn):8080"
    }
    foreach ($k in $Environment.Keys) { $envVars[$k] = "$($Environment[$k])" }
    $t0 = Get-Date
    Invoke-Deployment "loadgen-$Leg-$Trial" 'loadgen.bicep' ([ordered]@{
            location = $Location; image = $script:state.images.loadgen; envVars = $envVars; dbName = $script:state.current_db
        }) -WithSecrets | Out-Null
    $deadline = (Get-Date).AddMinutes(50)
    $aci = ''
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 20
        $aci = ((Invoke-Az @('container', 'show', '-g', $ResourceGroup, '-n', 'aci-c2a-loadgen',
                        '--query', 'containers[0].instanceView.currentState.state', '-o', 'tsv') -AllowFail -Attempts 1) -join '').Trim()
        if ($aci -eq 'Terminated') { break }
    }
    $script:state.loadgen_hours = [double]$script:state.loadgen_hours + ((Get-Date) - $t0).TotalHours
    Save-State
    if ($aci -ne 'Terminated') { Write-Warning "load generator still '$aci' after 50 min; collecting what is there" }
    return $aci
}

# One trial: [fresh API] -> load generator -> download -> Service Bus counters -> meta.
function Invoke-Trial {
    param([string]$Leg, [string]$Trial, [string]$Arch, [string]$Mode, [bool]$Seed, [bool]$ColdProbe, [long]$IdOffset, [switch]$KeepApi)
    $localDir = Join-Path $runDir "$Leg\$Trial"
    if (Test-Path $localDir) { Remove-Item -Recurse -Force $localDir }
    New-Item -ItemType Directory -Force -Path $localDir | Out-Null
    $image = if ($Arch -eq 'original') { $script:state.images.original } else { $script:state.images.hybrid }

    $meta = [ordered]@{ leg = $Leg; trial = $Trial; arch = $Arch; mode = $Mode; image = $image; cold_probe = $ColdProbe
        started_utc = Get-UtcNow; hours_since_created = [math]::Round((Get-HoursSinceCreated), 2) }
    if ($script:state.functions_last_activity_utc) {
        $meta.functions_idle_min = [math]::Round(((Get-Date).ToUniversalTime() - (ConvertTo-Utc $script:state.functions_last_activity_utc)).TotalMinutes, 1)
    }
    Write-Step ("[{0} {1}] {2}{3}" -f $Leg, $Trial, $Arch, $(if ($ColdProbe) { ", cold-start probe (Functions idle $($meta.functions_idle_min) min)" } else { '' }))
    if (-not $KeepApi) {
        $db = "c2a_{0}_{1}_{2}" -f $Leg, $Trial, (Get-Date -Format 'HHmmss')
        $meta.api = Set-Api -Image $image -Arch $Arch -DbName $db -DeploymentName "webapp-$Leg-$Trial"
    }
    $meta.database = $script:state.current_db

    $environment = [ordered]@{
        MODE = $Mode; SEED = $(if ($Seed) { 1 } else { 0 }); COLD_PROBE = $(if ($ColdProbe) { 1 } else { 0 }); ID_OFFSET = $IdOffset
        USER_COUNT = 20; APPROVERS = 3; WARMUP_RPS = 10; WARMUP_SECONDS = 30; LATENCY_RPS = 2; LATENCY_SECONDS = 120
        CAPACITY_STEPS = $CapacitySteps; CAPACITY_SECONDS = $CapacitySeconds
    }
    $meta.environment = $environment
    $aciState = Invoke-Loadgen -Leg $Leg -Trial $Trial -Environment $environment
    $meta.loadgen_state = $aciState
    $logs = Invoke-Az @('container', 'logs', '-g', $ResourceGroup, '-n', 'aci-c2a-loadgen') -AllowFail
    if ($logs) { Write-Utf8 (Join-Path $localDir 'aci.log') ($logs -join "`n") }
    Get-TrialFiles $Leg $Trial
    if (Test-Path (Join-Path $localDir 'rep.log')) {
        Get-Content (Join-Path $localDir 'rep.log') | Where-Object { $_ -match 'probe:|notifications:|FAILED|done in' } | ForEach-Object { Write-Host "      $_" }
    }

    if ($Arch -ne 'original') {
        $sb = [ordered]@{}
        foreach ($q in 'approval-notifications', 'workflow-events') {
            $sb[$q] = Invoke-Az @('servicebus', 'queue', 'show', '-g', $ResourceGroup, '--namespace-name', $script:state.infra.serviceBusNamespace,
                '-n', $q, '--query', 'countDetails', '-o', 'json') -Json -AllowFail
        }
        Save-Json $sb (Join-Path $localDir 'servicebus.json')
        $script:state.functions_last_activity_utc = Get-UtcNow
    }
    $meta.ended_utc = Get-UtcNow
    $meta.estimated_cost_eur = Get-EstimatedCost
    $meta.status = if (Test-TrialDone $Leg $Trial) { 'ok' } else { 'failed' }
    Save-Json $meta (Join-Path $localDir 'trial-meta.json')
    $script:state.trials = @($script:state.trials) + @([ordered]@{ leg = $Leg; trial = $Trial; status = $meta.status; started_utc = $meta.started_utc; ended_utc = $meta.ended_utc })
    Save-State
    Write-Step ("  -> {0}; {1:N2} h since creation, estimated spend {2:N2} EUR" -f $meta.status, (Get-HoursSinceCreated), $meta.estimated_cost_eur)
    return ($meta.status -eq 'ok')
}

# ── Steps ────────────────────────────────────────────────────────────────────────────────────────
function Step-Preflight {
    Write-Step 'preflight'
    Invoke-Az @('account', 'set', '--subscription', $Subscription) | Out-Null
    $current = ((Invoke-Az @('account', 'show', '--query', 'id', '-o', 'tsv')) -join '').Trim()
    if ($current -ne $Subscription) { throw "Azure CLI is on subscription $current, expected $Subscription" }
    foreach ($ns in $providers) {
        $s = ((Invoke-Az @('provider', 'show', '-n', $ns, '--query', 'registrationState', '-o', 'tsv')) -join '').Trim()
        if ($s -ne 'Registered') { Write-Step "  registering $ns"; Invoke-Az @('provider', 'register', '-n', $ns, '--wait') | Out-Null }
    }
    $running = @(Invoke-Docker @('ps', '--format', '{{.Names}}') | Where-Object { $_ -like 'c2a-bench-*' })
    if ($running.Count -and -not $Force) { throw "local benchmark containers are running ($($running -join ', ')); wait for run.ps1 to finish" }
    $ids = [ordered]@{}
    foreach ($k in $localImages.Keys) {
        $id = (Invoke-Docker @('image', 'inspect', '-f', '{{.Id}}', $localImages[$k]) -AllowFail) -join ''
        if (-not $id.StartsWith('sha256:')) { throw "local image $($localImages[$k]) not found; run ..\run.ps1 (it builds the images) first" }
        $ids[$k] = $id
    }
    $script:state.local_image_ids = $ids
    Save-State
    Write-Step "  subscription, providers, Docker and local images OK"
}

function Step-Guard {
    Write-Step 'guard: resource group, deadline and budget'
    $exists = ((Invoke-Az @('group', 'exists', '-n', $ResourceGroup)) -join '').Trim() -eq 'true'
    if (-not $exists) {
        if ($script:state.created_utc -and -not $Force) { throw "state says the group was created at $($script:state.created_utc) but it is gone; use a new -RunId" }
        $created = (Get-Date).ToUniversalTime()
        $script:state.created_utc = $created.ToString('yyyy-MM-ddTHH:mm:ssZ')
        $script:state.deadline_utc = $created.AddHours($DeadlineHours).ToString('yyyy-MM-ddTHH:mm:ssZ')
        Save-State
        Invoke-Az @('group', 'create', '-n', $ResourceGroup, '-l', $Location, '--tags', 'purpose=dp-thesis-cloud-test',
            "deleteAfterUtc=$($script:state.deadline_utc)", '-o', 'none') | Out-Null
    } elseif (-not $script:state.created_utc) {
        throw "resource group $ResourceGroup already exists but this run has no state; delete it or choose another -ResourceGroup"
    }
    $monthStart = '{0:yyyy-MM}-01T00:00:00Z' -f (Get-Date).ToUniversalTime()
    $guardParams = [ordered]@{
        location = $Location; deadlineUtc = $script:state.deadline_utc; budgetAmount = $BudgetEur; budgetStartDate = $monthStart
    }
    try { Invoke-Deployment 'guard' 'guard.bicep' $guardParams | Out-Null }
    catch {
        Write-Warning "guard deployment failed, retrying once in 60 s: $_"
        Start-Sleep -Seconds 60
        try { Invoke-Deployment 'guard' 'guard.bicep' $guardParams | Out-Null } catch { Write-Warning "guard deployment failed again: $_" }
    }
    # The deadline is the guard that matters (budget data arrives hours late): without it, nothing is built.
    $apps = @(Invoke-Az @('resource', 'list', '-g', $ResourceGroup, '--resource-type', 'Microsoft.Logic/workflows', '--query', '[].name', '-o', 'tsv') |
            ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    $roles = @(Invoke-Az @('role', 'assignment', 'list', '--scope', "/subscriptions/$Subscription/resourceGroups/$ResourceGroup",
            '--role', 'Contributor', '--query', '[].principalType', '-o', 'tsv') | ForEach-Object { "$_".Trim() } | Where-Object { $_ -eq 'ServicePrincipal' })
    if ($apps -notcontains 'logic-c2a-deadline' -or $roles.Count -lt 1) {
        throw 'the deadline Logic App or its role assignment is missing; not creating anything that costs money'
    }
    $budget = Invoke-Az @('consumption', 'budget', 'show', '--budget-name', 'budget-c2a-guard', '-g', $ResourceGroup, '-o', 'json') -Json -AllowFail -Attempts 1
    $budgetOk = [bool]$budget -and ($apps -contains 'logic-c2a-budget')
    if (-not $budgetOk) { Write-Warning 'budget guard missing: the deadline Logic App and this script remain as stops' }
    $script:state.guard = [ordered]@{ deadline_utc = $script:state.deadline_utc; budget_eur = $BudgetEur; budget_ok = $budgetOk; logic_apps = $apps }
    Save-State
    Write-Step ("  group $ResourceGroup deletes itself at $($script:state.deadline_utc)" + $(if ($budgetOk) { " or at $BudgetEur EUR actual cost" } else { ' (no budget guard)' }))
}

function Step-Registry {
    Write-Step 'registry'
    $out = Invoke-Deployment 'registry' 'registry.bicep' ([ordered]@{ location = $Location })
    $script:state.acr = $out.name.value
    $script:state.acr_server = $out.loginServer.value
    Save-State
}

function Step-Images {
    Write-Step 'images: build mock + load generator, push all four'
    $server = $script:state.acr_server
    $tag = Get-Date -Format 'yyyyMMddHHmm'
    $mockCtx = Join-Path $buildDir 'email-mock'
    $loadCtx = Join-Path $buildDir 'loadgen'
    foreach ($dir in $mockCtx, $loadCtx) { if (Test-Path $dir) { Remove-Item -Recurse -Force $dir } }
    New-Item -ItemType Directory -Force -Path $mockCtx, (Join-Path $loadCtx 'scripts') | Out-Null
    Copy-Item (Join-Path $cloudDir 'images\email-mock\Dockerfile') $mockCtx
    Copy-Item (Join-Path $benchDir 'email-mock\server.py') $mockCtx
    Copy-Item (Join-Path $cloudDir 'images\email-mock\serve_nodelay.py') $mockCtx
    Copy-Item (Join-Path $cloudDir 'images\loadgen\Dockerfile') $loadCtx
    foreach ($f in 'rep.sh', 'clock.js', 'sql.py') { Copy-Item (Join-Path $cloudDir "images\loadgen\$f") (Join-Path $loadCtx 'scripts') }
    foreach ($f in 'common.js', 'seed.js', 'load.js') { Copy-Item (Join-Path $benchDir "k6\$f") (Join-Path $loadCtx 'scripts') }

    $images = [ordered]@{
        original = "$server/c2a/api-original:$tag"
        hybrid   = "$server/c2a/api-hybrid:$tag"
        mock     = "$server/c2a/email-mock:$tag"
        loadgen  = "$server/c2a/loadgen:$tag"
    }
    Invoke-Docker @('build', '-t', $images.mock, $mockCtx) | Out-Null
    Invoke-Docker @('build', '-t', $images.loadgen, $loadCtx) | Out-Null
    Invoke-Docker @('tag', $localImages.original, $images.original) | Out-Null
    Invoke-Docker @('tag', $localImages.hybrid, $images.hybrid) | Out-Null
    Invoke-Az @('acr', 'login', '-n', $script:state.acr) | Out-Null
    foreach ($k in $images.Keys) {
        $t0 = Get-Date
        Invoke-Docker @('push', $images[$k]) | Out-Null
        Write-Step ("  pushed {0} ({1:N0} s)" -f $k, ((Get-Date) - $t0).TotalSeconds)
    }
    $script:state.images = $images
    Save-State
}

function Step-Infra {
    Write-Step 'infra: storage, logs, Service Bus, MySQL, plans, Function App (MySQL takes ~10 min)'
    Initialize-Secrets
    $out = Invoke-Deployment 'infra' 'infra.bicep' ([ordered]@{ location = $Location; retryBackoff = $false }) -WithSecrets
    $infra = [ordered]@{}
    foreach ($p in $out.PSObject.Properties) { $infra[$p.Name] = $p.Value.value }
    $script:state.infra = $infra
    $script:state.mock_fqdn = $infra.mockFqdn
    $script:state.functions_backoff = 'false'
    Save-State
    Write-Step "  MySQL $($infra.mysqlFqdn), Functions $($infra.functionApp)"
}

# ZipFile.CreateFromDirectory in Windows PowerShell 5.1 (.NET Framework) writes '\' into entry names (30 of 69
# entries in the local smoke test), which zip readers on the Functions side need not treat as a separator.
# Build the archive entry by entry with '/' and refuse a package without the files the host needs.
function New-FunctionsZip([string]$Source, [string]$Destination) {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $root = (Get-Item -LiteralPath $Source).FullName.TrimEnd('\') + '\'
    $zip = [System.IO.Compression.ZipFile]::Open($Destination, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($file in Get-ChildItem -LiteralPath $Source -Recurse -File -Force) {
            $name = $file.FullName.Substring($root.Length).Replace('\', '/')
            [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $file.FullName, $name,
                [System.IO.Compression.CompressionLevel]::Optimal)
        }
    } finally { $zip.Dispose() }
    $read = [System.IO.Compression.ZipFile]::OpenRead($Destination)
    try { $names = @($read.Entries | ForEach-Object { $_.FullName }) } finally { $read.Dispose() }
    $problems = @()
    if (@($names | Where-Object { $_ -match '\\' }).Count) { $problems += 'entries with a backslash' }
    foreach ($required in 'host.json', 'functions.metadata', 'worker.config.json') {
        if ($names -notcontains $required) { $problems += "missing $required" }
    }
    if (-not @($names | Where-Object { $_ -like '.azurefunctions/*' }).Count) { $problems += 'missing .azurefunctions/' }
    if ($problems) { throw "functions package is not deployable: $($problems -join ', ')" }
    Write-Step ("  package: {0} entries, {1:N1} MB" -f $names.Count, ((Get-Item -LiteralPath $Destination).Length / 1MB))
}

function Step-Functions {
    Write-Step 'functions: package from the local image, deploy'
    $dir = Join-Path $buildDir 'functions'
    $zip = Join-Path $buildDir 'functions.zip'
    foreach ($p in $dir, $zip) { if (Test-Path $p) { Remove-Item -Recurse -Force $p } }
    New-Item -ItemType Directory -Force -Path $buildDir | Out-Null
    Invoke-Docker @('rm', '-f', 'c2a-func-extract') -AllowFail | Out-Null
    Invoke-Docker @('create', '--name', 'c2a-func-extract', $localImages.functions) | Out-Null
    try { Invoke-Docker @('cp', 'c2a-func-extract:/home/site/wwwroot', $dir) | Out-Null }
    finally { Invoke-Docker @('rm', '-f', 'c2a-func-extract') -AllowFail | Out-Null }
    New-FunctionsZip $dir $zip
    Invoke-Az @('functionapp', 'deployment', 'source', 'config-zip', '-g', $ResourceGroup, '-n', $script:state.infra.functionApp,
        '--src', $zip, '--timeout', '900', '-o', 'none') | Out-Null
    $names = @()
    for ($i = 0; $i -lt 8 -and $names.Count -lt 2; $i++) {
        Start-Sleep -Seconds 20
        $names = @(Invoke-Az @('functionapp', 'function', 'list', '-g', $ResourceGroup, '-n', $script:state.infra.functionApp,
                '--query', '[].name', '-o', 'tsv') -AllowFail -Attempts 1 | Where-Object { $_ })
    }
    Write-Step "  functions: $(($names | ForEach-Object { ($_ -split '/')[-1] }) -join ', ')"
    if ($names.Count -lt 2) { throw 'the Function App lists fewer than 2 functions after deployment' }
    $script:state.functions_deployed_utc = Get-UtcNow
    $script:state.functions_last_activity_utc = Get-UtcNow
    Save-State
}

function Step-Mock {
    Write-Step 'mock: e-mail mock in Container Instances'
    $out = Invoke-Deployment 'mock' 'mock.bicep' ([ordered]@{ location = $Location; image = $script:state.images.mock })
    $script:state.mock_fqdn = $out.fqdn.value
    Save-State
    if (-not (Wait-Http "http://$($script:state.mock_fqdn):8080/health" 300)) { throw 'e-mail mock not reachable' }
    Write-Step "  mock at http://$($script:state.mock_fqdn):8080"
}

# Runs one trial; an exception (API not starting, a deployment error) counts as a failed trial. Several
# failures in a row mean something systematic is wrong: stop instead of spending money on more.
$script:consecutiveFailures = 0
function Invoke-GuardedTrial([hashtable]$TrialArgs) {
    $ok = $false
    try { $ok = Invoke-Trial @TrialArgs }
    catch { Write-Warning ("trial {0} {1} failed: {2}" -f $TrialArgs.Leg, $TrialArgs.Trial, $_) }
    if ($ok) { $script:consecutiveFailures = 0 } else { $script:consecutiveFailures++ }
    if ($script:consecutiveFailures -ge 3) { throw "$($script:consecutiveFailures) failed trials in a row; stopping" }
    return $ok
}

function Step-Legs {
    foreach ($leg in $Legs) {
        if ($leg -ne 'original') { Set-FunctionsBackoff ($leg -eq 'hybridrp') }
        for ($rep = 1; $rep -le $Reps; $rep++) {
            $trial = "rep$rep"
            if (Test-TrialDone $leg $trial) { Write-Step "[$leg $trial] already done, skipping"; continue }
            if (-not (Test-TimeLeft 0.25)) { return }
            # Cold start: the first hybrid trial starts while the Functions have not run since deployment.
            $coldProbe = ($leg -eq 'hybrid' -and $rep -eq 1)
            $offset = [long](($legIndex[$leg] * 100 + $rep) * 100000)
            $ok = Invoke-GuardedTrial @{ Leg = $leg; Trial = $trial; Arch = $leg; Mode = 'rep'; Seed = $true; ColdProbe = $coldProbe; IdOffset = $offset }
            if (-not $ok -and (Test-TimeLeft 0.25)) {
                Write-Step "  retrying $leg $trial once with a fresh database"
                Invoke-GuardedTrial @{ Leg = $leg; Trial = $trial; Arch = $leg; Mode = 'rep'; Seed = $true; ColdProbe = $false; IdOffset = $offset + 50000 } | Out-Null
            }
        }
    }
}

function Step-Probes {
    if ($Probes -le 0) { return }
    Write-Step "probes: cold starts after $ProbeIdleMinutes min without Functions activity (hybrid configuration)"
    Set-FunctionsBackoff $false
    $needApi = $true
    for ($p = 1; $p -le $Probes; $p++) {
        $trial = "probe$p"
        if (Test-TrialDone 'probe' $trial) { $needApi = $false; continue }
        if (-not (Test-TimeLeft (($ProbeIdleMinutes + 6) / 60.0))) { return }
        $seed = $false
        if ($needApi -or $script:state.current_arch -ne 'hybrid') {
            Set-Api -Image $script:state.images.hybrid -Arch 'hybrid' -DbName ("c2a_probe_{0}" -f (Get-Date -Format 'HHmmss')) -DeploymentName "webapp-probe-$p" | Out-Null
            $needApi = $false
            $seed = $true
        }
        $idleSince = ConvertTo-Utc $script:state.functions_last_activity_utc
        $wait = ($idleSince.AddMinutes($ProbeIdleMinutes) - (Get-Date).ToUniversalTime()).TotalSeconds
        if ($wait -gt 0) {
            Write-Step ("  waiting {0:N0} min: no Functions activity since {1:HH:mm} UTC" -f ($wait / 60), $idleSince)
            Start-Sleep -Seconds ([int][math]::Ceiling($wait))
        }
        $ok = Invoke-GuardedTrial @{ Leg = 'probe'; Trial = $trial; Arch = 'hybrid'; Mode = 'probe'; Seed = $seed; ColdProbe = $true
            IdOffset = [long]((400 + $p) * 100000); KeepApi = $true }
        # A failed probe may have left the users unregistered: the next probe starts on a fresh database.
        if (-not $ok) { $needApi = $true }
    }
}

function Invoke-LogQuery([string]$Name, [string]$Query, [string]$Timespan) {
    $file = Join-Path $azureDir "query-$Name.json"
    Write-Utf8 $file (@{ query = $Query; timespan = $Timespan } | ConvertTo-Json -Compress)
    $result = Invoke-Az @('rest', '--method', 'post', '--url', "https://api.loganalytics.io/v1/workspaces/$($script:state.infra.logAnalyticsCustomerId)/query",
        '--resource', 'https://api.loganalytics.io', '--body', "@$file", '-o', 'json') -Json -AllowFail
    if ($result) { Save-Json $result (Join-Path $azureDir "logs-$Name.json") } else { Write-Warning "log query $Name failed" }
}

function Step-Collect {
    Write-Step 'collect: Azure Monitor metrics and Function logs (before the resources are deleted)'
    $start = $script:state.created_utc
    $end = Get-UtcNow
    $last = @($script:state.trials | Where-Object { $_.ended_utc } | Select-Object -Last 1)
    if ($last.Count -and ((Get-Date).ToUniversalTime() - (ConvertTo-Utc $last[0].ended_utc)).TotalMinutes -lt 5) {
        Write-Step '  waiting 4 min for the last telemetry to be ingested'
        Start-Sleep -Seconds 240
        $end = Get-UtcNow
    }
    $resources = Invoke-Az @('resource', 'list', '-g', $ResourceGroup, '-o', 'json') -Json
    Save-Json $resources (Join-Path $azureDir 'resources.json')
    $types = @('Microsoft.Web/serverFarms', 'Microsoft.Web/sites', 'Microsoft.DBforMySQL/flexibleServers',
        'Microsoft.ServiceBus/namespaces', 'Microsoft.ContainerInstance/containerGroups')
    $wanted = @('Average', 'Maximum', 'Total', 'Count')
    foreach ($r in $resources) {
        if ($types -notcontains $r.type) { continue }
        $definitions = @(Invoke-Az @('monitor', 'metrics', 'list-definitions', '--resource', $r.id,
                '--query', '[].{name:name.value,aggs:supportedAggregationTypes}', '-o', 'json') -Json -AllowFail)
        # A request fails as a whole if one metric does not support an aggregation, so metrics are
        # grouped by the aggregations they support (at most 10 per request).
        $groups = [ordered]@{}
        foreach ($d in $definitions) {
            if (-not $d) { continue }
            $aggs = @($wanted | Where-Object { @($d.aggs) -contains $_ })
            if (-not $aggs.Count) { continue }
            $key = $aggs -join ','
            if (-not $groups.Contains($key)) { $groups[$key] = New-Object System.Collections.ArrayList }
            [void]$groups[$key].Add($d.name)
        }
        $series = @()
        foreach ($key in $groups.Keys) {
            $names = @($groups[$key])
            for ($i = 0; $i -lt $names.Count; $i += 10) {
                $batch = @($names[$i..([math]::Min($i + 9, $names.Count - 1))])
                $azArgs = @('monitor', 'metrics', 'list', '--resource', $r.id, '--metrics') + $batch +
                    @('--interval', 'PT1M', '--start-time', $start, '--end-time', $end, '--aggregation') + ($key -split ',') + @('-o', 'json')
                $res = Invoke-Az $azArgs -Json -AllowFail -Attempts 2
                if ($res) { $series += @($res.value) }
            }
        }
        if ($r.type -eq 'Microsoft.ServiceBus/namespaces') {
            $res = Invoke-Az @('monitor', 'metrics', 'list', '--resource', $r.id, '--metrics', 'IncomingMessages', 'OutgoingMessages',
                'ActiveMessages', 'DeadletteredMessages', '--filter', "EntityName eq '*'", '--interval', 'PT1M', '--start-time', $start,
                '--end-time', $end, '--aggregation', 'Average', 'Maximum', 'Total', '-o', 'json') -Json -AllowFail -Attempts 2
            if ($res) { Save-Json $res.value (Join-Path $azureDir "metrics-$($r.name)-per-queue.json") }
        }
        Save-Json $series (Join-Path $azureDir "metrics-$($r.name).json")
        Write-Step ("  metrics {0}: {1} series" -f $r.name, $series.Count)
    }
    $span = "$start/$end"
    Invoke-LogQuery 'executions-per-minute' 'AppRequests | summarize executions = sum(ItemCount), instances = dcount(AppRoleInstance), p50_ms = percentile(DurationMs, 50), p95_ms = percentile(DurationMs, 95), failed = sumif(ItemCount, Success == false) by minute = bin(TimeGenerated, 1m), OperationName | order by minute asc' $span
    Invoke-LogQuery 'instances' 'AppRequests | summarize first_seen = min(TimeGenerated), last_seen = max(TimeGenerated), executions = sum(ItemCount) by AppRoleInstance | order by first_seen asc' $span
    Invoke-LogQuery 'host-starts' 'AppTraces | where Message has_any ("Host started", "Host initialized", "Job host started", "Starting Host", "Host lock lease acquired") | project TimeGenerated, AppRoleInstance, Message | order by TimeGenerated asc' $span
    Invoke-LogQuery 'exceptions' 'AppExceptions | summarize count = sum(ItemCount) by minute = bin(TimeGenerated, 1m), OperationName, ProblemId | order by minute asc' $span
    Invoke-LogQuery 'ingestion' 'Usage | where IsBillable == true | summarize MB = sum(Quantity) by DataType' $span
    $script:state.collected_utc = $end
    Save-State
}

function Step-Teardown {
    Write-Step "teardown: deleting resource group $ResourceGroup (takes a few minutes)"
    $exists = ((Invoke-Az @('group', 'exists', '-n', $ResourceGroup)) -join '').Trim() -eq 'true'
    if ($exists) { Invoke-Az @('group', 'delete', '-n', $ResourceGroup, '--yes', '-o', 'none') | Out-Null }
    $exists = ((Invoke-Az @('group', 'exists', '-n', $ResourceGroup)) -join '').Trim() -eq 'true'
    if ($exists) { throw "resource group $ResourceGroup still exists after delete" }
    if (Test-Path $secretParams) { Remove-Item -Force $secretParams }
    foreach ($img in (Get-MapValues $script:state.images)) { if ($img) { Invoke-Docker @('rmi', $img) -AllowFail | Out-Null } }
    $script:state.deleted_utc = Get-UtcNow
    $script:state.estimated_cost_eur = Get-EstimatedCost
    Save-State
    Write-Step ("  deleted. {0:N2} h from creation to deletion, estimated spend {1:N2} EUR (list prices)" -f (Get-HoursSinceCreated), $script:state.estimated_cost_eur)
}

function Show-Status {
    Write-Step "run $RunId, resource group $ResourceGroup"
    foreach ($k in 'created_utc', 'deadline_utc', 'deleted_utc', 'api_host', 'mock_fqdn', 'current_arch', 'current_db', 'functions_backoff') {
        if ($script:state[$k]) { Write-Host ("  {0,-20} {1}" -f $k, $script:state[$k]) }
    }
    foreach ($t in @($script:state.trials)) { if ($t) { Write-Host ("  {0,-9} {1,-7} {2,-7} {3} -> {4}" -f $t.leg, $t.trial, $t.status, $t.started_utc, $t.ended_utc) } }
    if ($script:state.created_utc) { Write-Host ("  {0:N2} h since creation, estimated spend {1:N2} EUR" -f (Get-HoursSinceCreated), (Get-EstimatedCost)) }
}

# ── Main ─────────────────────────────────────────────────────────────────────────────────────────
$script:state = Read-State
if ($Step -contains 'status') { Show-Status; return }

$order = @('preflight', 'guard', 'registry', 'images', 'infra', 'functions', 'mock', 'legs', 'probes', 'collect', 'teardown')
$steps = if ($Step -contains 'all') { $order } else { @($order | Where-Object { $Step -contains $_ }) }
Start-Transcript -Path (Join-Path $runDir 'cloud-run.log') -Append | Out-Null
try {
    Invoke-Az @('account', 'set', '--subscription', $Subscription) | Out-Null
    foreach ($s in $steps) { & "Step-$s" }
    Show-Status
} catch {
    Write-Warning "cloud run failed: $_"
    # With -Step all, or whenever this invocation was meant to end with the teardown, nothing is left running.
    if (($Step -contains 'all' -or $Step -contains 'teardown') -and -not $KeepOnFailure) {
        try { Step-Collect } catch { Write-Warning "collect failed: $_" }
        Step-Teardown
    }
    throw
} finally {
    Stop-Transcript | Out-Null
}
