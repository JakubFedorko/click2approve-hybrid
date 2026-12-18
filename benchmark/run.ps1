<#
.SYNOPSIS
    Fair, repeatable comparison of the original and hybrid click2approve architectures.

.DESCRIPTION
    Architectures (-Architectures)
      original  monolith; Hangfire sends notifications in-process
      hybrid    first hybrid iteration: the API publishes to Service Bus inside the request and Azure
                Functions send; a failed send is redelivered at once (up to MaxDeliveryCount, then DLQ)
      hybridrp  second iteration: the same images as hybrid with the reliability patterns switched on
                (transactional outbox in the API, retry with exponential back-off in the Functions).
                It runs only the experiments listed in -PatternsExperiments (default realistic, fanout,
                outage); the analysis compares it with both other architectures.

    Every trial runs on a freshly created Docker Compose stack with identical CPU/memory limits.
    Architectures are interleaved (run 1: original -> hybrid -> hybridrp, run 2: the reverse, ...), so
    every pair of architectures swaps order from run to run and slow drift of the host affects both
    sides equally. k6 runs in a container on the stack network, so no Windows/WSL port proxy sits on
    the measured path, and k6 shares a clock with the email mock.

    Experiments (-Suite)
      core      realistic + stubbed modes (see -Mode):
                  realistic  side effects really happen. Original: Hangfire (in-process, MemoryStorage)
                             sends every notification through the ACS SDK to the email mock. Hybrid: the
                             API publishes to the Service Bus emulator; a containerised Azure Functions
                             host consumes and sends.
                             Phases: startup, idle, warm-up, latency, durability (restart), capacity.
                  stubbed    side effects disabled in both (control). Phases: startup, idle, warm-up,
                             latency, capacity up to saturation.
      fanout    submit latency and notification delay for 1/3/5/10 approvers per request
      outage    email provider down for N seconds during a burst; recovery, dead letters, DLQ replay
      soak      sustained moderate load for N minutes; memory growth and latency stability
      highload  original only, side effects on, stepped load up to saturation (in-process cost)
      all       every experiment above

    Presets (-Preset), estimated for -Suite all and all three architectures: quick (~1 h),
    standard (~5 h), thorough (~13 h; ~10.5 h without hybridrp).
    An interrupted run can be resumed: pass the same -OutDir; trials with status 'ok' are skipped.

.EXAMPLE
    .\run.ps1 -Preset thorough -Suite all            # everything, overnight
.EXAMPLE
    .\run.ps1 -Preset quick -Suite all               # smoke test of every experiment
.EXAMPLE
    .\run.ps1 -Preset thorough -Suite all -OutDir results\20261026_220000   # resume
#>
[CmdletBinding()]
param(
    [ValidateSet('quick', 'standard', 'thorough')]
    [string]$Preset = 'standard',
    [ValidateSet('core', 'fanout', 'outage', 'soak', 'highload', 'all')]
    [string[]]$Suite = @('core'),
    [ValidateSet('realistic', 'stubbed', 'both')]
    [string]$Mode = 'both',
    [int]$Runs,                 # overrides the preset's number of core runs
    [int]$ExtraRuns,            # overrides the number of runs of fanout/outage/soak/highload
    [switch]$Quick,             # shorthand for -Preset quick
    [switch]$SkipBuild,
    [switch]$Strict,            # abort on pre-flight warnings (battery power, foreign containers, ...)
    [ValidateSet('original', 'hybrid', 'hybridrp')]
    [string[]]$Architectures = @('original', 'hybrid', 'hybridrp'),
    # Experiments in which hybridrp takes part (stubbed would only measure the outbox writing to a stub).
    [ValidateSet('realistic', 'stubbed', 'fanout', 'outage', 'soak')]
    [string[]]$PatternsExperiments = @('realistic', 'fanout', 'outage'),
    [string]$OriginalRepo = (Join-Path $PSScriptRoot '..\..\c2a-original'),
    [string]$HybridRepo = (Join-Path $PSScriptRoot '..\..\c2a-hybrid'),
    [string]$OutDir,
    [string]$RealisticSteps,
    [string]$StubbedSteps,
    [int]$StepSeconds
)

$ErrorActionPreference = 'Stop'
if ($Quick) { $Preset = 'quick' }

# ── Configuration ──────────────────────────────────────────────────────────────────────────────
$cfg = [ordered]@{
    Preset                   = $Preset
    UserCount                = 20
    Approvers                = 3
    WarmupRps                = 10
    LatencyRps               = 2
    DrainIdleSeconds         = 20     # stop waiting for emails after this long without progress
    EmailDelayMs             = 150    # simulated email-provider latency per send
    BurstRps                 = 15
    BurstEmailDelayMs        = 500    # slower provider during the durability test, to build a backlog
    RestartAfterSeconds      = 2
    DurabilityIdleSeconds    = 45     # > Service Bus lock duration (30 s), so redeliveries are awaited
    OutageRps                = 5
    SoakRps                  = 8
    FanoutRps                = 2
    CooldownSeconds          = 15
    K6Image                  = 'grafana/k6:1.7.1'
}
# Stubbed and highload probe the API tier up to saturation. Realistic, soak, fanout and outage stay below
# the Service Bus emulator's throttling threshold (~10-15 submits/s sustained, error 50002); above it the
# results would describe the emulator, not the architecture.
$presets = @{
    quick    = [ordered]@{
        CoreRuns = 1; FanoutRuns = 1; OutageRuns = 1; SoakRuns = 1; HighloadRuns = 1
        IdleSeconds = 5; WarmupSeconds = 10; LatencySeconds = 20; CapacitySeconds = 10
        StubbedSteps = '10,50,100,200'; RealisticSteps = '5,10'; HighloadSteps = '10,50,100,200'
        BurstSeconds = 5; DurabilityTimeoutSeconds = 120; DrainTimeoutSeconds = 60
        OutageBurstSeconds = 10; OutageSeconds = 45; RecoverySeconds = 180
        SoakMinutes = 2; FanoutApprovers = '1,3,10'; FanoutSeconds = 20
    }
    standard = [ordered]@{
        CoreRuns = 5; FanoutRuns = 2; OutageRuns = 3; SoakRuns = 2; HighloadRuns = 2
        IdleSeconds = 20; WarmupSeconds = 20; LatencySeconds = 60; CapacitySeconds = 20
        StubbedSteps = '10,25,50,75,100,150,200,300'; RealisticSteps = '2,5,10'; HighloadSteps = '10,25,50,75,100,150,200'
        BurstSeconds = 10; DurabilityTimeoutSeconds = 180; DrainTimeoutSeconds = 120
        OutageBurstSeconds = 20; OutageSeconds = 90; RecoverySeconds = 300
        SoakMinutes = 5; FanoutApprovers = '1,3,5,10'; FanoutSeconds = 30
    }
    thorough = [ordered]@{
        CoreRuns = 10; FanoutRuns = 3; OutageRuns = 5; SoakRuns = 3; HighloadRuns = 3
        IdleSeconds = 30; WarmupSeconds = 30; LatencySeconds = 120; CapacitySeconds = 30
        StubbedSteps = '10,25,50,75,100,125,150,175,200,250,300'; RealisticSteps = '2,4,6,8,10'; HighloadSteps = '10,25,50,75,100,125,150,200'
        BurstSeconds = 10; DurabilityTimeoutSeconds = 180; DrainTimeoutSeconds = 120
        OutageBurstSeconds = 20; OutageSeconds = 90; RecoverySeconds = 360
        SoakMinutes = 10; FanoutApprovers = '1,3,5,10'; FanoutSeconds = 40
    }
}
foreach ($key in $presets[$Preset].Keys) { $cfg[$key] = $presets[$Preset][$key] }
if ($Runs) { $cfg.CoreRuns = $Runs }
if ($ExtraRuns) { foreach ($key in 'FanoutRuns', 'OutageRuns', 'SoakRuns', 'HighloadRuns') { $cfg[$key] = $ExtraRuns } }
if ($RealisticSteps) { $cfg.RealisticSteps = $RealisticSteps }
if ($StubbedSteps) { $cfg.StubbedSteps = $StubbedSteps }
if ($StepSeconds) { $cfg.CapacitySeconds = $StepSeconds }

$suites = if ($Suite -contains 'all') { @('core', 'fanout', 'outage', 'soak', 'highload') } else { @($Suite) }
$experiments = @()
foreach ($s in $suites) {
    if ($s -eq 'core') {
        if ($Mode -ne 'stubbed') { $experiments += 'realistic' }
        if ($Mode -ne 'realistic') { $experiments += 'stubbed' }
    } else {
        $experiments += $s
    }
}
$runsFor = @{
    realistic = $cfg.CoreRuns; stubbed = $cfg.CoreRuns; fanout = $cfg.FanoutRuns
    outage = $cfg.OutageRuns; soak = $cfg.SoakRuns; highload = $cfg.HighloadRuns
}

$composeDir = Join-Path $PSScriptRoot 'compose'
$k6Dir = Join-Path $PSScriptRoot 'k6'
if (-not $OutDir) { $OutDir = Join-Path $PSScriptRoot ("results\" + (Get-Date -Format 'yyyyMMdd_HHmmss')) }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path

$env:ORIGINAL_REPO = (Resolve-Path $OriginalRepo).Path
$env:HYBRID_REPO = (Resolve-Path $HybridRepo).Path
$env:EMAIL_DELAY_MS = "$($cfg.EmailDelayMs)"

$emailConnection = 'endpoint=http://email-mock:8080/;accesskey=YmVuY2htYXJr'
$emulatorConnection = 'Endpoint=sb://servicebus;SharedAccessKeyName=RootManageSharedAccessKey;SharedAccessKey=SAS_KEY_VALUE;UseDevelopmentEmulator=true;'
$mockUrl = 'http://localhost:8025'

# ── Helpers ────────────────────────────────────────────────────────────────────────────────────
function Write-Step([string]$Message) { Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $Message) -ForegroundColor Cyan }
function Now-Ms { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }

function Invoke-Docker {
    param([string[]]$Arguments, [switch]$AllowFail)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $output = & docker @Arguments 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $previous
    if ($code -ne 0 -and -not $AllowFail) {
        throw "docker $($Arguments -join ' ') failed with exit code $code`n$($output -join "`n")"
    }
    return $output
}

# hybridrp is hybrid.yaml with RELIABILITY_PATTERNS=true, under its own project name (own containers,
# network and volumes), so its trials and logs never mix with those of hybrid.
function Get-ComposeFile([string]$Arch) { if ($Arch -like 'hybrid*') { 'hybrid' } else { $Arch } }

function Invoke-Compose([string]$Arch, [string[]]$Arguments, [switch]$AllowFail) {
    $env:RELIABILITY_PATTERNS = if ($Arch -eq 'hybridrp') { 'true' } else { 'false' }
    $file = Join-Path $composeDir "$(Get-ComposeFile $Arch).yaml"
    $base = @('compose', '-p', "c2a-bench-$Arch", '-f', $file, '--profile', 'realistic', '--profile', 'tools')
    Invoke-Docker -Arguments ($base + $Arguments) -AllowFail:$AllowFail
}

# Architectures taking part in an experiment, in the order given by -Architectures.
function Get-ArchsFor([string]$Experiment) {
    if ($Experiment -eq 'highload') { return @($Architectures | Where-Object { $_ -eq 'original' }) }
    @($Architectures | Where-Object { $_ -ne 'hybridrp' -or $PatternsExperiments -contains $Experiment })
}

function Container([string]$Arch, [string]$Service) { "c2a-bench-$Arch-$Service-1" }

function Wait-Until([scriptblock]$Condition, [int]$TimeoutSeconds, [string]$Label) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 250
    }
    throw "Timed out after $TimeoutSeconds s waiting for $Label"
}

function Test-Http([string]$Url, [string]$Method = 'GET') {
    try {
        $body = if ($Method -eq 'POST') { '{}' } else { $null }
        Invoke-WebRequest -Uri $Url -Method $Method -Body $body -ContentType 'application/json' -UseBasicParsing -TimeoutSec 2 | Out-Null
        return $true
    } catch [System.Net.WebException] {
        # Any HTTP status (e.g. 400/401 from the login endpoint) means the server is up.
        return ($null -ne $_.Exception.Response)
    } catch {
        return $false
    }
}

function Test-Healthy([string]$ContainerName) {
    $state = Invoke-Docker -Arguments @('inspect', '-f', '{{.State.Health.Status}}', $ContainerName) -AllowFail
    return ($state -join '') -eq 'healthy'
}

function Get-Cgroup([string]$ContainerName) {
    $script = 'cat /sys/fs/cgroup/cpu.stat; echo memory_current $(cat /sys/fs/cgroup/memory.current); echo memory_peak $(cat /sys/fs/cgroup/memory.peak 2>/dev/null || echo 0); grep Threads /proc/1/status'
    $lines = Invoke-Docker -Arguments @('exec', $ContainerName, 'sh', '-c', $script) -AllowFail
    $result = [ordered]@{ ts_ms = (Now-Ms) }
    foreach ($line in $lines) {
        $parts = ($line -replace ':', '') -split '\s+'
        if ($parts.Count -ge 2 -and $parts[1] -match '^\d+$') { $result[$parts[0]] = [int64]$parts[1] }
    }
    return $result
}

# Two background samplers: `docker stats` for memory (~1 sample per 2-3 s, it waits for a CPU delta),
# and cgroup cpu.stat of the application containers (~1 per s) for exact cumulative CPU time.
function Start-Sampler([string[]]$Containers, [string]$File, [string[]]$CpuContainers) {
    $stats = Start-Job -ArgumentList @($Containers, $File) -ScriptBlock {
        param($names, $file)
        while ($true) {
            $ts = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
            $lines = & docker stats --no-stream --format '{{.Name}};{{.CPUPerc}};{{.MemUsage}}' @names 2>$null
            foreach ($line in $lines) { Add-Content -Path $file -Value "$ts;$line" -Encoding UTF8 }
        }
    }
    $cpuFile = $File -replace 'stats-', 'cpu-'
    $cpu = Start-Job -ArgumentList @($CpuContainers, $cpuFile) -ScriptBlock {
        param($names, $file)
        while ($true) {
            foreach ($name in $names) {
                $ts = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                $usage = & docker exec $name cat /sys/fs/cgroup/cpu.stat 2>$null | Where-Object { $_ -like 'usage_usec*' }
                if ($usage) { Add-Content -Path $file -Value "$ts;$name;$(($usage -split ' ')[1])" -Encoding UTF8 }
            }
            Start-Sleep -Milliseconds 500
        }
    }
    return @($stats, $cpu)
}

function Stop-Sampler($Jobs) {
    foreach ($job in @($Jobs)) {
        if ($job) { Stop-Job $job | Out-Null; Remove-Job $job -Force | Out-Null }
    }
}

function Invoke-K6([hashtable]$Ctx, [string]$Script, [string]$SummaryName, [hashtable]$Env) {
    $envs = [ordered]@{ BASE_URL = 'http://api:5555'; USER_COUNT = $cfg.UserCount; APPROVERS = $cfg.Approvers }
    if ($SummaryName) { $envs.SUMMARY_PATH = "/results/$SummaryName" }
    foreach ($key in $Env.Keys) { $envs[$key] = $Env[$key] }
    $dockerArgs = @('run', '--rm', '--network', "c2a-bench-$($Ctx.Arch)_default", '--cpus', '2', '--memory', '3g',
        '-v', "${k6Dir}:/scripts:ro", '-v', "$($Ctx.TrialDir):/results")
    foreach ($key in $envs.Keys) { $dockerArgs += @('-e', "$key=$($envs[$key])") }
    $dockerArgs += @($cfg.K6Image, 'run', '--quiet', "/scripts/$Script")
    $output = Invoke-Docker -Arguments $dockerArgs -AllowFail
    $output | Where-Object { $_ -match '^\[|^\s+s\d{4}|level=error' } | ForEach-Object { Write-Host "      $_" }
    $warnings = @($output | Where-Object { $_ -match 'level=warning' }).Count
    if ($warnings) { Write-Host "      ($warnings k6 warnings, e.g. request timeouts)" }
    if ($SummaryName) {
        $path = Join-Path $Ctx.TrialDir $SummaryName
        if (-not (Test-Path $path)) { throw "k6 did not write $SummaryName`n$($output -join "`n")" }
        return (Get-Content $path -Raw | ConvertFrom-Json)
    }
}

function Invoke-Load([hashtable]$Ctx, [string]$Name, [string]$Steps, [int]$Seconds, [hashtable]$Extra = @{}) {
    $envs = @{ STEPS = $Steps; STEP_SECONDS = $Seconds; TEST_NAME = $Name }
    foreach ($key in $Extra.Keys) { $envs[$key] = $Extra[$key] }
    Invoke-K6 -Ctx $Ctx -Script 'load.js' -SummaryName "$Name.json" -Env $envs
}

function Get-OkCount($Summary) { ($Summary.steps | Measure-Object -Property ok -Sum).Sum }

function Get-Mock([switch]$Raw) {
    $suffix = if ($Raw) { '?raw=1' } else { '' }
    Invoke-RestMethod -Uri "$mockUrl/stats$suffix" -TimeoutSec 10
}
function Reset-Mock { Invoke-RestMethod -Uri "$mockUrl/admin/reset" -Method Post -TimeoutSec 5 | Out-Null }
# Returns the mock's own clock (ms) at the moment the configuration changed.
function Set-Mock([int]$DelayMs, [bool]$Fail = $false) {
    $response = Invoke-RestMethod -Uri "$mockUrl/admin/config" -Method Post -ContentType 'application/json' `
        -Body (@{ delay_ms = $DelayMs; fail = $Fail } | ConvertTo-Json) -TimeoutSec 5
    return [int64]$response.now_ms
}

# Waits until `Expected` distinct notifications arrived, or delivery stalls for IdleSeconds, or timeout.
function Wait-Drain([int64]$Expected, [int]$IdleSeconds, [int]$TimeoutSeconds) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $lastCount = -1
    $lastChange = Get-Date
    while ((Get-Date) -lt $deadline) {
        $stats = Get-Mock
        if ($stats.unique_recipients -ge $Expected) { return $stats }
        if ($stats.received -ne $lastCount) { $lastCount = $stats.received; $lastChange = Get-Date }
        elseif (((Get-Date) - $lastChange).TotalSeconds -ge $IdleSeconds) { return $stats }
        Start-Sleep -Seconds 1
    }
    return (Get-Mock)
}

# Waits until no new email has arrived for a few seconds (lets stragglers from a previous phase land).
function Wait-MockQuiet([int]$QuietSeconds = 3, [int]$TimeoutSeconds = 60) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $last = -1; $since = Get-Date
    while ((Get-Date) -lt $deadline) {
        $count = (Get-Mock).received
        if ($count -ne $last) { $last = $count; $since = Get-Date }
        elseif (((Get-Date) - $since).TotalSeconds -ge $QuietSeconds) { return }
        Start-Sleep -Milliseconds 500
    }
}

function Invoke-SbTools([hashtable]$Ctx, [string]$Command) {
    $output = Invoke-Compose $Ctx.Arch @('run', '--rm', '-T', '--no-deps', 'sbtools', $Command, 'approval-notifications')
    $json = $output | Where-Object { $_ -like '{*' } | Select-Object -Last 1
    if (-not $json) { throw "sbtools $Command returned no result:`n$($output -join "`n")" }
    return ($json | ConvertFrom-Json)
}

function Save-Json($Object, [string]$Path) {
    $Object | ConvertTo-Json -Depth 12 | Set-Content -Path $Path -Encoding UTF8
}

function Get-HostInfo {
    $cs = Get-CimInstance Win32_ComputerSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $battery = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
    $plan = ((powercfg /getactivescheme) -join ' ') -replace '^.*\((.*)\).*$', '$1'
    # Windows 11 "Power mode" overlay (Settings > System > Power): best performance / balanced / efficiency.
    $overlay = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes' -ErrorAction SilentlyContinue).ActiveOverlayAcPowerScheme
    $overlayName = switch ($overlay) {
        'ded574b5-45a0-4f42-8737-46345c09c238' { 'Best performance' }
        '961cc777-2547-4f9d-8174-7d86181b8a7a' { 'Best power efficiency' }
        '00000000-0000-0000-0000-000000000000' { 'Balanced' }
        default { if ($overlay) { $overlay } else { 'unknown' } }
    }
    [ordered]@{
        model = "$($cs.Manufacturer) $($cs.Model)"
        cpu = $cpu.Name.Trim()
        logical_processors = [int]$cpu.NumberOfLogicalProcessors
        ram_gb = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
        on_ac_power = (-not $battery) -or ($battery.BatteryStatus -eq 2)
        power_plan = $plan
        power_mode_ac = $overlayName
    }
}

# ── Trial phases ───────────────────────────────────────────────────────────────────────────────
function Start-Stack([hashtable]$Ctx) {
    $arch = $Ctx.Arch
    $env:EMAIL_ENABLED = if ($Ctx.Realistic) { 'true' } else { 'false' }
    $env:EMAIL_CONNECTION = if ($Ctx.Realistic) { $emailConnection } else { '' }
    $env:HYBRID_SB_CONNECTION = if ($Ctx.HasFunctions) { $emulatorConnection } else { '' }

    Invoke-Compose $arch @('down', '-v', '--remove-orphans') -AllowFail | Out-Null
    $infra = @('db')
    if ($Ctx.Realistic) { $infra += 'email-mock' }
    if ($Ctx.HasFunctions) { $infra += @('sqlserver', 'servicebus', 'azurite') }
    Invoke-Compose $arch (@('up', '-d', '--no-build') + $infra) | Out-Null
    Wait-Until { Test-Healthy (Container $arch 'db') } 180 'MySQL' | Out-Null
    if ($Ctx.Realistic) { Wait-Until { Test-Http "$mockUrl/health" } 60 'email mock' | Out-Null }
    if ($Ctx.HasFunctions) {
        $sb = Container $arch 'servicebus'
        Wait-Until {
            if (((Invoke-Docker -Arguments @('inspect', '-f', '{{.State.Running}}', $sb) -AllowFail) -join '') -ne 'true') {
                throw "Service Bus emulator exited:`n$((Invoke-Docker -Arguments @('logs', '--tail', '15', $sb) -AllowFail) -join "`n")"
            }
            (Invoke-Docker -Arguments @('logs', $sb) -AllowFail) -match 'Successfully Up'
        } 300 'Service Bus emulator' | Out-Null
    }

    # API time-to-ready: container start -> first HTTP response (includes EF EnsureCreated on an empty DB).
    $t0 = Now-Ms
    Invoke-Compose $arch @('up', '-d', '--no-build', '--no-deps', 'api') | Out-Null
    Wait-Until { Test-Http 'http://localhost:5555/api/account/login' 'POST' } 180 'API' | Out-Null
    $Ctx.Trial.startup_ms = (Now-Ms) - $t0
    Write-Step "  API ready in $($Ctx.Trial.startup_ms) ms"

    if ($Ctx.HasFunctions) {
        $t0 = Now-Ms
        Invoke-Compose $arch @('up', '-d', '--no-build', '--no-deps', 'functions') | Out-Null
        Wait-Until { Test-Http 'http://localhost:7071/' } 180 'Functions host' | Out-Null
        $Ctx.Trial.functions_startup_ms = (Now-Ms) - $t0
        Write-Step "  Functions host ready in $($Ctx.Trial.functions_startup_ms) ms"
    }

    Invoke-K6 -Ctx $Ctx -Script 'seed.js' -Env @{}
    if ($Ctx.Realistic) {
        # Email:IsEnabled=true turns on RequireConfirmedEmail; confirm the synthetic users directly.
        Invoke-Docker -Arguments @('exec', (Container $arch 'db'), 'mysql', '-uuser', '-ppassword', 'click2approve',
            '-e', 'UPDATE AspNetUsers SET EmailConfirmed=1;') | Out-Null
        Wait-MockQuiet; Reset-Mock
    }
}

function Invoke-Idle([hashtable]$Ctx) {
    Write-Step "  idle footprint ($($cfg.IdleSeconds) s)"
    $Ctx.Trial.idle_start = [ordered]@{}
    foreach ($c in $Ctx.AppContainers) { $Ctx.Trial.idle_start[$c] = Get-Cgroup $c }
    $sampler = Start-Sampler $Ctx.Sampled (Join-Path $Ctx.TrialDir 'stats-idle.csv') $Ctx.AppContainers
    Start-Sleep -Seconds $cfg.IdleSeconds
    Stop-Sampler $sampler
    $Ctx.Trial.idle = [ordered]@{}
    foreach ($c in $Ctx.AppContainers) { $Ctx.Trial.idle[$c] = Get-Cgroup $c }
}

function Invoke-Warmup([hashtable]$Ctx, [string]$Name) {
    Write-Step "  $Name"
    $warm = Invoke-Load $Ctx $Name "$($cfg.WarmupRps)" $cfg.WarmupSeconds
    if ($Ctx.Realistic) {
        Wait-Drain ((Get-OkCount $warm) * $cfg.Approvers) $cfg.DrainIdleSeconds $cfg.DrainTimeoutSeconds | Out-Null
        Wait-MockQuiet; Reset-Mock
    }
}

function Invoke-Latency([hashtable]$Ctx) {
    Write-Step "  unloaded latency ($($cfg.LatencyRps) req/s, $($cfg.LatencySeconds) s)"
    $sampler = Start-Sampler $Ctx.Sampled (Join-Path $Ctx.TrialDir 'stats-latency.csv') $Ctx.AppContainers
    $lat = Invoke-Load $Ctx 'latency' "$($cfg.LatencyRps)" $cfg.LatencySeconds
    Stop-Sampler $sampler
    if ($Ctx.Realistic) {
        $expected = (Get-OkCount $lat) * $cfg.Approvers
        $Ctx.Trial.latency_email = Wait-Drain $expected $cfg.DrainIdleSeconds $cfg.DrainTimeoutSeconds
        $Ctx.Trial.latency_email | Add-Member -NotePropertyName expected -NotePropertyValue $expected
        Wait-MockQuiet; Reset-Mock
    }
}

function Invoke-Durability([hashtable]$Ctx) {
    Write-Step '  durability: backlog + application-tier restart'
    Set-Mock $cfg.BurstEmailDelayMs | Out-Null
    $burst = Invoke-Load $Ctx 'burst' "$($cfg.BurstRps)" $cfg.BurstSeconds
    Start-Sleep -Seconds $cfg.RestartAfterSeconds
    $atRestart = Get-Mock
    Invoke-Docker -Arguments (@('restart') + $Ctx.AppContainers) | Out-Null
    Wait-Until { Test-Http 'http://localhost:5555/api/account/login' 'POST' } 180 'API after restart' | Out-Null
    $expected = (Get-OkCount $burst) * $cfg.Approvers
    $final = Wait-Drain $expected $cfg.DurabilityIdleSeconds $cfg.DurabilityTimeoutSeconds
    $Ctx.Trial.durability = [ordered]@{
        expected = $expected
        delivered_before_restart = $atRestart.unique_recipients
        delivered_unique = $final.unique_recipients
        duplicates = $final.duplicates
        burst_end_ms = ($burst.steps | Select-Object -Last 1).window_end_ms
        last_email_ms = $final.last_ms
        email = $final
    }
    Write-Step ("  durability: {0}/{1} delivered ({2} duplicates)" -f $final.unique_recipients, $expected, $final.duplicates)
    Set-Mock $cfg.EmailDelayMs | Out-Null
    Wait-MockQuiet; Reset-Mock
}

function Invoke-Capacity([hashtable]$Ctx, [string]$Steps) {
    Write-Step "  capacity steps [$Steps] x $($cfg.CapacitySeconds) s"
    $Ctx.Trial.capacity_cgroup_before = [ordered]@{}
    foreach ($c in $Ctx.AppContainers) { $Ctx.Trial.capacity_cgroup_before[$c] = Get-Cgroup $c }
    $sampler = Start-Sampler $Ctx.Sampled (Join-Path $Ctx.TrialDir 'stats-capacity.csv') $Ctx.AppContainers
    $cap = Invoke-Load $Ctx 'capacity' $Steps $cfg.CapacitySeconds
    $Ctx.Trial.capacity_cgroup_after = [ordered]@{}
    foreach ($c in $Ctx.AppContainers) { $Ctx.Trial.capacity_cgroup_after[$c] = Get-Cgroup $c }
    if ($Ctx.Realistic) {
        $expected = (Get-OkCount $cap) * $cfg.Approvers
        $email = Wait-Drain $expected $cfg.DrainIdleSeconds $cfg.DrainTimeoutSeconds
        $email | Add-Member -NotePropertyName expected -NotePropertyValue $expected
        $email | Add-Member -NotePropertyName load_end_ms -NotePropertyValue (($cap.steps | Select-Object -Last 1).window_end_ms)
        $Ctx.Trial.capacity_email = $email
        Write-Step ("  capacity notifications: {0}/{1} delivered within the drain window" -f $email.unique_recipients, $expected)
    }
    Stop-Sampler $sampler
    $Ctx.Trial.final_cgroup = [ordered]@{}
    foreach ($c in $Ctx.AppContainers) { $Ctx.Trial.final_cgroup[$c] = Get-Cgroup $c }
}

function Invoke-Fanout([hashtable]$Ctx) {
    $Ctx.Trial.fanout = @()
    foreach ($n in ($cfg.FanoutApprovers -split ',' | ForEach-Object { [int]$_ })) {
        Write-Step "  fan-out: $n approver(s) per request"
        Wait-MockQuiet; Reset-Mock
        $res = Invoke-Load $Ctx "fanout-$n" "$($cfg.FanoutRps)" $cfg.FanoutSeconds @{ APPROVERS = $n }
        $expected = (Get-OkCount $res) * $n
        $email = Wait-Drain $expected $cfg.DrainIdleSeconds $cfg.DrainTimeoutSeconds
        $Ctx.Trial.fanout += [ordered]@{ approvers = $n; expected = $expected; latency_ms = $res.steps[0].latency_ms; email = $email }
    }
}

function Invoke-Outage([hashtable]$Ctx) {
    Write-Step "  outage: provider down $($cfg.OutageSeconds) s, burst $($cfg.OutageRps) req/s x $($cfg.OutageBurstSeconds) s"
    Wait-MockQuiet; Reset-Mock
    $sampler = Start-Sampler $Ctx.Sampled (Join-Path $Ctx.TrialDir 'stats-outage.csv') $Ctx.AppContainers
    $started = Get-Date
    $outageStart = Set-Mock $cfg.EmailDelayMs $true
    $burst = Invoke-Load $Ctx 'outage-burst' "$($cfg.OutageRps)" $cfg.OutageBurstSeconds
    $remaining = $cfg.OutageSeconds - ((Get-Date) - $started).TotalSeconds
    if ($remaining -gt 0) { Start-Sleep -Seconds ([math]::Ceiling($remaining)) }
    $restored = Set-Mock $cfg.EmailDelayMs $false
    $expected = (Get-OkCount $burst) * $cfg.Approvers
    # Hangfire and the back-off retry (hybridrp) wait longer and longer between attempts, so both get the
    # whole recovery window. The first hybrid redelivers immediately; after the lock duration without
    # progress nothing more will come.
    $idle = if ($Ctx.Arch -eq 'hybrid') { $cfg.DurabilityIdleSeconds } else { $cfg.RecoverySeconds }
    $afterRecovery = Wait-Drain $expected $idle $cfg.RecoverySeconds
    $outage = [ordered]@{
        expected = $expected
        outage_start_ms = $outageStart
        restored_ms = $restored
        failed_attempts = $afterRecovery.failed
        delivered_after_recovery = $afterRecovery.unique_recipients
        duplicates = $afterRecovery.duplicates
        last_email_ms = $afterRecovery.last_ms
    }
    Write-Step ("  outage: {0}/{1} delivered after recovery ({2} failed provider calls)" -f $afterRecovery.unique_recipients, $expected, $afterRecovery.failed)
    if ($Ctx.HasFunctions) {
        $counts = Invoke-SbTools $Ctx 'count'
        $outage.dead_lettered = $counts.deadLettered
        $outage.active_after_recovery = $counts.active
        if ($counts.deadLettered -gt 0) {
            $replay = Invoke-SbTools $Ctx 'replay'
            $outage.replayed = $replay.replayed
            $outage.replay_ms = (Get-Mock).now_ms
            $afterReplay = Wait-Drain $expected $cfg.DurabilityIdleSeconds $cfg.DrainTimeoutSeconds
            $outage.delivered_after_replay = $afterReplay.unique_recipients
            $outage.duplicates = $afterReplay.duplicates
            Write-Step ("  outage: {0} dead-lettered, replayed {1}, {2}/{3} delivered after replay" -f $counts.deadLettered, $replay.replayed, $afterReplay.unique_recipients, $expected)
        }
    }
    Stop-Sampler $sampler
    Save-Json (Get-Mock -Raw) (Join-Path $Ctx.TrialDir 'outage-email.json')
    $Ctx.Trial.outage = $outage
}

function Invoke-Soak([hashtable]$Ctx) {
    Write-Step "  soak: $($cfg.SoakRps) req/s for $($cfg.SoakMinutes) min"
    Wait-MockQuiet; Reset-Mock
    $sampler = Start-Sampler $Ctx.Sampled (Join-Path $Ctx.TrialDir 'stats-soak.csv') $Ctx.AppContainers
    $soak = Invoke-Load $Ctx 'soak' "$($cfg.SoakRps)" 60 @{ STEP_REPEAT = $cfg.SoakMinutes }
    Stop-Sampler $sampler
    $expected = (Get-OkCount $soak) * $cfg.Approvers
    $email = Wait-Drain $expected $cfg.DrainIdleSeconds $cfg.DrainTimeoutSeconds
    $email | Add-Member -NotePropertyName expected -NotePropertyValue $expected
    $Ctx.Trial.soak_email = $email
    $Ctx.Trial.soak_final_cgroup = [ordered]@{}
    foreach ($c in $Ctx.AppContainers) { $Ctx.Trial.soak_final_cgroup[$c] = Get-Cgroup $c }
}

# ── One trial ──────────────────────────────────────────────────────────────────────────────────
function Invoke-Trial([string]$Arch, [string]$Experiment, [int]$Run, [int]$Order) {
    $trialDir = Join-Path $OutDir "$Experiment\run$Run-$Arch"
    $trialFile = Join-Path $trialDir 'trial.json'
    if (Test-Path $trialFile) {
        if ((Get-Content $trialFile -Raw | ConvertFrom-Json).status -eq 'ok') {
            Write-Step "[$Experiment run $Run] $Arch : already completed, skipping"
            return
        }
        Remove-Item -Recurse -Force $trialDir
    }
    New-Item -ItemType Directory -Force -Path $trialDir | Out-Null

    $realistic = $Experiment -ne 'stubbed'
    $hasFunctions = $realistic -and $Arch -like 'hybrid*'
    $api = Container $Arch 'api'
    $appContainers = @($api) + $(if ($hasFunctions) { @(Container $Arch 'functions') } else { @() })
    $sampled = $appContainers + @(Container $Arch 'db')
    if ($realistic) { $sampled += @(Container $Arch 'email-mock') }
    if ($hasFunctions) { $sampled += @((Container $Arch 'servicebus'), (Container $Arch 'sqlserver')) }
    $ctx = @{
        Arch = $Arch; Realistic = $realistic; HasFunctions = $hasFunctions; TrialDir = $trialDir
        AppContainers = $appContainers; Sampled = $sampled
        Trial = [ordered]@{ arch = $Arch; experiment = $Experiment; mode = $Experiment; run = $Run; order = $Order; config = $cfg }
    }

    Write-Step "[$Experiment run $Run/$($runsFor[$Experiment])] $Arch : fresh stack"
    try {
        Start-Stack $ctx
        switch ($Experiment) {
            'realistic' { Invoke-Idle $ctx; Invoke-Warmup $ctx 'warmup'; Invoke-Latency $ctx; Invoke-Durability $ctx; Invoke-Warmup $ctx 'warmup2'; Invoke-Capacity $ctx $cfg.RealisticSteps }
            'stubbed'   { Invoke-Idle $ctx; Invoke-Warmup $ctx 'warmup'; Invoke-Latency $ctx; Invoke-Capacity $ctx $cfg.StubbedSteps }
            'fanout'    { Invoke-Warmup $ctx 'warmup'; Invoke-Fanout $ctx }
            'outage'    { Invoke-Warmup $ctx 'warmup'; Invoke-Outage $ctx }
            'soak'      { Invoke-Idle $ctx; Invoke-Warmup $ctx 'warmup'; Invoke-Soak $ctx }
            'highload'  { Invoke-Warmup $ctx 'warmup'; Invoke-Capacity $ctx $cfg.HighloadSteps }
        }
        $ctx.Trial.status = 'ok'
    } catch {
        $ctx.Trial.status = 'failed'
        $ctx.Trial.error = "$_"
        Write-Warning "Trial $Experiment/$Arch/run$Run failed: $_"
    } finally {
        Invoke-Compose $Arch @('logs', '--no-color', '--tail', '3000') -AllowFail | Set-Content -Path (Join-Path $trialDir 'compose.log') -Encoding UTF8
        Save-Json $ctx.Trial $trialFile
        Invoke-Compose $Arch @('down', '-v', '--remove-orphans') -AllowFail | Out-Null
        Start-Sleep -Seconds $cfg.CooldownSeconds
    }
}

function Get-EstimatedSeconds([string]$Experiment) {
    $steps = { param($list) @($list -split ',').Count }
    switch ($Experiment) {
        'realistic' { 160 + $cfg.IdleSeconds + 2 * $cfg.WarmupSeconds + $cfg.LatencySeconds + 90 + (& $steps $cfg.RealisticSteps) * $cfg.CapacitySeconds }
        'stubbed'   { 80 + $cfg.IdleSeconds + $cfg.WarmupSeconds + $cfg.LatencySeconds + (& $steps $cfg.StubbedSteps) * $cfg.CapacitySeconds }
        'fanout'    { 130 + $cfg.WarmupSeconds + (& $steps $cfg.FanoutApprovers) * ($cfg.FanoutSeconds + 15) }
        'outage'    { 190 + $cfg.WarmupSeconds + $cfg.OutageSeconds + $cfg.RecoverySeconds * 0.6 }
        'soak'      { 160 + $cfg.IdleSeconds + $cfg.WarmupSeconds + 60 * $cfg.SoakMinutes }
        'highload'  { 140 + $cfg.WarmupSeconds + (& $steps $cfg.HighloadSteps) * $cfg.CapacitySeconds }
    }
}

# ── Main ───────────────────────────────────────────────────────────────────────────────────────
Start-Transcript -Path (Join-Path $OutDir 'run.log') -Append | Out-Null
try {
    Write-Step "Results: $OutDir"
    $hostInfo = Get-HostInfo
    $dockerInfo = (Invoke-Docker -Arguments @('info', '--format', '{{.NCPU}};{{.MemTotal}};{{.ServerVersion}};{{.KernelVersion}}')) -join ''
    $infoParts = $dockerInfo -split ';'

    # Pre-flight: conditions that silently distort long runs.
    $problems = @()
    if (-not $hostInfo.on_ac_power) { $problems += 'running on battery power' }
    if ($hostInfo.power_mode_ac -ne 'Best performance') { $problems += "Windows power mode is '$($hostInfo.power_mode_ac)', not 'Best performance'" }
    if ([int]$infoParts[0] -lt 14) { $problems += "Docker has only $($infoParts[0]) CPUs (realistic hybrid stack + k6 is capped at ~14)" }
    if ([int64]$infoParts[1] -lt 11GB) { $problems += ("Docker VM has {0:N1} GB memory (>= 12 GB recommended)" -f ([int64]$infoParts[1] / 1GB)) }
    $foreign = Invoke-Docker -Arguments @('ps', '--format', '{{.Names}}') | Where-Object { $_ -and $_ -notlike 'c2a-bench-*' }
    if ($foreign) { $problems += "other containers are running: $($foreign -join ', ')" }
    $freeGb = (Get-PSDrive ($OutDir.Substring(0, 1))).Free / 1GB
    if ($freeGb -lt 20) { $problems += ("only {0:N0} GB free disk space" -f $freeGb) }
    foreach ($p in $problems) { Write-Warning "Pre-flight: $p" }
    if ($problems -and $Strict) { throw 'Pre-flight checks failed (-Strict).' }

    $total = 0
    foreach ($e in $experiments) {
        $total += (Get-EstimatedSeconds $e) * $runsFor[$e] * @(Get-ArchsFor $e).Count
    }
    Write-Step ("Preset '{0}', experiments: {1}, architectures: {2}. Estimated duration: ~{3:N1} h" -f `
        $Preset, ($experiments -join ', '), ($Architectures -join ', '), ($total / 3600))

    if (-not $SkipBuild) {
        # hybrid and hybridrp share their images; build each compose file once.
        $built = @{}
        foreach ($arch in $Architectures) {
            $file = Get-ComposeFile $arch
            if ($built[$file]) { continue }
            $built[$file] = $true
            Write-Step "building $file images"
            Invoke-Compose $arch @('build') | Out-Null
        }
        Invoke-Docker -Arguments @('pull', '-q', $cfg.K6Image) | Out-Null
    }

    Push-Location $env:HYBRID_REPO
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $hybridCommit = (& git rev-parse --short HEAD 2>$null) -join ''
    $hybridBranch = (& git rev-parse --abbrev-ref HEAD 2>$null) -join ''
    $hybridDirty = [bool]((& git status --porcelain 2>$null) -join '')
    $ErrorActionPreference = $prev
    Pop-Location

    $images = [ordered]@{}
    foreach ($image in @('c2a-bench/api-original:latest', 'c2a-bench/api-hybrid:latest', 'c2a-bench/functions:latest')) {
        $size = (Invoke-Docker -Arguments @('image', 'inspect', '-f', '{{.Size}}', $image) -AllowFail) -join ''
        if ($size -match '^\d+$') { $images[$image] = [int64]$size }
    }
    $metaPath = Join-Path $OutDir 'meta.json'
    if (-not (Test-Path $metaPath)) {
        Save-Json ([ordered]@{
            started = (Get-Date).ToString('o')
            host = $hostInfo
            preflight_warnings = $problems
            docker = [ordered]@{ cpus = [int]$infoParts[0]; mem_bytes = [int64]$infoParts[1]; version = $infoParts[2]; kernel = $infoParts[3] }
            hybrid_repo = [ordered]@{ path = $env:HYBRID_REPO; branch = $hybridBranch; commit = $hybridCommit; dirty = $hybridDirty }
            original_repo = $env:ORIGINAL_REPO
            image_bytes = $images
            experiments = $experiments; runs = $runsFor; runs_core = $cfg.CoreRuns; architectures = $Architectures
            patterns_experiments = $PatternsExperiments
            config = $cfg
        }) $metaPath
    }

    foreach ($e in $experiments) {
        $archs = @(Get-ArchsFor $e)
        if (-not $archs.Count) { continue }
        for ($run = 1; $run -le $runsFor[$e]; $run++) {
            # Interleave: odd runs keep the given order, even runs reverse it.
            $order = if ($run % 2 -eq 1) { $archs } else { @($archs[($archs.Count - 1)..0]) }
            $i = 0
            foreach ($arch in $order) { $i++; Invoke-Trial -Arch $arch -Experiment $e -Run $run -Order $i }
        }
    }

    Write-Step 'analysing'
    # Default pair (original vs. hybrid) into $OutDir; pairs with hybridrp into $OutDir\<A>-vs-<B>.
    foreach ($pair in @('original,hybrid', 'hybrid,hybridrp', 'original,hybridrp')) {
        $a, $b = $pair -split ','
        if (-not (($Architectures -contains $a) -and ($Architectures -contains $b))) { continue }
        $compare = if ($pair -eq 'original,hybrid') { @() } else { @('--compare', $pair) }
        if (Get-Command python -ErrorAction SilentlyContinue) {
            Write-Step "  $a vs. $b"
            & python (Join-Path $PSScriptRoot 'analyze.py') $OutDir @compare
        } else {
            Write-Warning "Python not found; run: python analyze.py `"$OutDir`" $($compare -join ' ')"
        }
    }
    Write-Step "done -> $OutDir"
} finally {
    Stop-Transcript | Out-Null
}
