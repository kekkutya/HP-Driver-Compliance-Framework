<#
.SYNOPSIS
    HP Driver Compliance Framework - DriverDeployer

.DESCRIPTION
    Evaluates whether the latest complete Evaluation snapshot is eligible
    for deployment and, when eligible, hands the deployment to the PSADT package.

    DriverDeployer does not implement user interaction, defer handling or HPIA
    installation. Those responsibilities belong to the deployment PSADT.

    The PSADT owns the fixed HPIA deployment scope and parameters. DriverDeployer
    only determines whether deployment may start and whether an SPList is supplied.

.EXECUTION
    Normal:
      - Requires framework Enabled=1 and DriverDeployer Enabled=1.
      - Requires a complete valid Evaluation snapshot:
        .success + .manifest.json + .splist.txt.
      - Uses the latest valid snapshot, including occurrence-specific snapshots.
      - Does not redeploy a snapshot with a matching .deployed completion marker.
      - Applies ring eligibility.
      - Re-applies the current framework ExcludeSoftPaqs list immediately before
        deployment.
      - Creates Deployment.request.json and Deployment.splist.txt.
      - Creates Deployment.active and starts PSADT.

    -ForceRun:
      - Requires a complete valid Evaluation snapshot.
      - Bypasses framework/component Enabled state and ring eligibility.
      - ExcludeSoftPaqs remains enforced.
      - An existing Deployment.active flag is not bypassed.

    -ForceAll:
      - Does not use an Evaluation snapshot or snapshot SPList.
      - Bypasses framework/component Enabled state, ring eligibility and
        ExcludeSoftPaqs.
      - Bypasses PSADT.
      - Verifies/updates HPIA before processing.
      - Performs a fail-closed Analyze/List preflight using the fixed
        AutoInstallable scope.
      - Does not remediate when HPIA reports generic OS reference exit code 4104.
      - Builds a transient ForceAll SPList from preflight recommendations with
        explicit SSMCompliant=True.
      - Installs only the frozen transient ForceAll SPList.
      - Normal and ForceRun do not bypass an existing Deployment.active ownership flag.
      - ForceAll ownership handling belongs to its dedicated direct-HPIA remediation path.

    Retry limit:
      - Normal and deferred snapshot-based execution may start HPIA up to three
        times per snapshot. A new snapshot starts a new counter.
      - An explicit ForceRun bypasses the automatic attempt limit.

    Ownership contract:
      - DriverDeployer creates Deployment.active immediately before PSADT
        launch.
      - While the flag exists, later DriverDeployer executions perform no action.
      - PSADT keeps the flag while the deployment is active or deferred.
      - PSADT removes the flag when the deployment reaches a final result.
      - If PSADT cannot be started, DriverDeployer removes the newly created flag.

.REGISTRY
    Framework:
      HKLM\SOFTWARE\HPDriverComplianceFramework
        Enabled
        ExcludeSoftPaqs

    DriverDeployer:
      HKLM\SOFTWARE\HPDriverComplianceFramework\DriverDeployer
        Enabled
        Ring
        BroadDelayDays

.CONFIGURATION
    Configuration precedence:
      1. Built-in defaults defined in the Built-in Configuration Defaults block.
      2. Registry / enterprise policy values override matching built-in defaults.

    For standalone environments without centralized policy management, the
    built-in defaults can be customized before deployment.

.DEFAULTS
    Built-in defaults:
      FrameworkEnabled    = False
      DeployerEnabled     = False
      ExcludeSoftPaqs     = none
      Ring                = Broad
      BroadDelayDays      = 21

    These built-in defaults represent the Broad deployment policy.

    Pilot snapshots are deploy-eligible immediately. Broad snapshots become
    deploy-eligible BroadDelayDays after the successful Evaluation snapshot
    timestamp.

    Deployment executable and arguments are framework constants:
      C:\HPIA\DriverDeployment\Invoke-AppDeployToolkit.exe
      -DeploymentType Install -DeployMode Interactive

.OUTPUT
    Component log:
      C:\HPIA\IAReport\DriverDeployer-<ComputerName>.log

    Deployment handoff:
      C:\HPIA\IAReport\Deployment\Deployment.request.json
      C:\HPIA\IAReport\Deployment\Deployment.splist.txt
      C:\HPIA\IAReport\Deployment\Deployment.active

    Persistent deployment retry state:
      C:\HPIA\IAReport\Deployment\Deployment.retry.json

    ForceAll transient state:
      C:\HPIA\IAReport\ForceAll\ForceAll.splist.txt

    Persistent deployment completion state:
      C:\HPIA\IAReport\Snapshots\Evaluation-<yyyy-MM-Wn>.deployed

.RETENTION
    DriverDeployer does not maintain evaluation snapshot history.

    DriverEvaluator owns evaluation snapshot retention, including the persistent
    .deployed completion marker. Deployment.active, Deployment.request.json and
    Deployment.splist.txt belong to the transient deployment handoff workflow.
    Deployment.retry.json is retained across handoff and defer cleanup and tracks
    the most recent snapshot's HPIA start count; selecting a new snapshot starts
    a new count.

    ForceAll.splist.txt is transient ForceAll execution state and is removed
    after successful ForceAll processing.

.NOTES
    ComponentVersion is injected by the release workflow.
#>

[CmdletBinding()]
param(
    [switch]$ForceRun,
    [switch]$ForceAll
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"

$FrameworkName = "HP Driver Compliance Framework"
$ScriptName = "DriverDeployer"
$ComponentVersion = "__COMPONENT_VERSION__"

$HPIALifecycleModulePath = Join-Path -Path $PSScriptRoot -ChildPath 'HPIALifecycle.psm1'
$HPDCFLoggingModulePath = Join-Path -Path $PSScriptRoot -ChildPath 'HPDCFLogging.psm1'
$HPDCFConfigurationModulePath = Join-Path -Path $PSScriptRoot -ChildPath 'HPDCFConfiguration.psm1'
$HPDCFStateManagementModulePath = Join-Path -Path $PSScriptRoot -ChildPath 'HPDCFStateManagement.psm1'
Import-Module -Name $HPIALifecycleModulePath -ErrorAction Stop
Import-Module -Name $HPDCFLoggingModulePath -ErrorAction Stop
Import-Module -Name $HPDCFConfigurationModulePath -ErrorAction Stop
Import-Module -Name $HPDCFStateManagementModulePath -ErrorAction Stop

$FrameworkRegistryPath = "HKLM:\SOFTWARE\HPDriverComplianceFramework"
$ComponentRegistryPath = "$FrameworkRegistryPath\DriverDeployer"

$IAReportFolder = "C:\HPIA\IAReport"
$SnapshotFolder = Join-Path $IAReportFolder "Snapshots"
$DeploymentFolder = Join-Path $IAReportFolder "Deployment"
$LogFile = Join-Path $IAReportFolder "$ScriptName-$env:COMPUTERNAME.log"
$RequestFile = Join-Path $DeploymentFolder "Deployment.request.json"
$DeploymentSPListFile = Join-Path $DeploymentFolder "Deployment.splist.txt"
$ActiveFlagFile = Join-Path $DeploymentFolder "Deployment.active"
$DeploymentRetryStateFile = Join-Path $DeploymentFolder "Deployment.retry.json"
$MaximumDeploymentAttempts = 3
$ForceAllFolder = Join-Path $IAReportFolder "ForceAll"
$ForceAllSPListFile = Join-Path $ForceAllFolder "ForceAll.splist.txt"

# ============================================================
# Built-in Configuration Defaults
# ============================================================
# Customize these values before deployment for standalone environments.
# Registry / enterprise policy values override matching defaults when present.

$DefaultFrameworkEnabled = $false
$DefaultDeployerEnabled = $false
$DefaultExcludeSoftPaqs = @()
$DefaultRing = "Broad"
$DefaultBroadDelayDays = 21
$ConnectivityProbeUri = "https://hpia.hpcloud.hp.com/"
$ConnectivityProbeTimeoutSeconds = 10
$DeploymentCommand = "C:\HPIA\DriverDeployment\Invoke-AppDeployToolkit.exe"
$DeploymentArguments = "-DeploymentType Install -DeployMode Interactive"
$HPIACommand = "C:\HPIA\HP Image Assistant\HPImageAssistant.exe"
$HPIAForceAllPreflightArguments = '/Operation:Analyze /Category:Drivers,Software,Firmware,Accessories /Selection:All /InstallType:AutoInstallable /Action:List /Noninteractive /Debug /ReportFolder:"C:\HPIA\IAReport"'
$HPIAForceAllInstallArguments = "/Operation:Analyze /Action:Install /SPList:`"$ForceAllSPListFile`" /AutoCleanup /Noninteractive /Debug /ReportFolder:`"$IAReportFolder`""
$HPIATimeoutMinutes = 90
$DeploymentActiveStaleAfterHours = 24
$DeferredSnapshotRecoveryAfterHours = 24
$HPIAExecutionMutexName = 'Global\HPDriverComplianceFramework-HPIA'
$DriverDeploymentScript = "C:\HPIA\DriverDeployment\Invoke-AppDeployToolkit.ps1"
$PSADTDeferHistoryPath = "HKLM:\SOFTWARE\PSAppDeployToolkit\DeferHistory"


$ExecutionId = [guid]::NewGuid().ToString()
$Timer = [Diagnostics.Stopwatch]::StartNew()
$Outcome = "NoAction"
$Reason = ""
$SnapshotExecutionId = ""
$EffectiveSoftPaqCount = 0
$Mutex = $null
$MutexAcquired = $false
function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet("INFO","WARNING","ERROR")][string]$Level = "INFO"
    )

    Write-HPDCFLog -Path $LogFile -Message $Message -Level $Level
}

Initialize-HPDCFLog -Path $LogFile

function Get-RegObject([string]$Path) {
    if (Test-Path -LiteralPath $Path) {
        return Get-ItemProperty -LiteralPath $Path -ErrorAction Stop
    }
    return $null
}

function Get-Enabled($Object,[string]$Scope,[bool]$DefaultValue) {
    if ($null -eq $Object) { return $DefaultValue }

    $Property = $Object.PSObject.Properties["Enabled"]
    if ($null -eq $Property) { return $DefaultValue }

    $v = [int]$Property.Value
    if ($v -notin @(0,1)) { throw "$Scope Enabled must be REG_DWORD 0 or 1." }
    return ($v -eq 1)
}

function Get-OptionalRegistryValue {
    param(
        $Object,
        [Parameter(Mandatory)][string]$Name
    )

    if ($null -eq $Object) {
        return $null
    }

    $Property = $Object.PSObject.Properties[$Name]
    if ($null -eq $Property) {
        return $null
    }

    return $Property.Value
}

function Get-DeploymentRetryState {
    if (-not (Test-Path -LiteralPath $DeploymentRetryStateFile -PathType Leaf)) {
        return [pscustomobject]@{
            Valid = $true
            SnapshotExecutionId = ""
            AttemptCount = 0
        }
    }

    try {
        $state = Get-Content -LiteralPath $DeploymentRetryStateFile -Raw -ErrorAction Stop |
            ConvertFrom-Json -ErrorAction Stop

        if (
            $null -eq $state -or
            $null -eq $state.PSObject.Properties['SnapshotExecutionId'] -or
            $null -eq $state.PSObject.Properties['AttemptCount']
        ) {
            throw "Retry state is missing required fields."
        }

        $stateSnapshotExecutionId = [string]$state.SnapshotExecutionId
        $stateAttemptCount = 0
        $attemptCountIsValid = [int]::TryParse([string]$state.AttemptCount, [ref]$stateAttemptCount)
        $stateStatus = [string]$state.Status

        if (
            [string]::IsNullOrWhiteSpace($stateSnapshotExecutionId) -or
            -not $attemptCountIsValid -or
            $stateAttemptCount -lt 1 -or
            $stateAttemptCount -gt 1000 -or
            $stateStatus -notin @('InProgress', 'Completed', 'TimedOut')
        ) {
            throw "Retry state does not contain a valid snapshot execution ID, attempt count, or status."
        }

        return [pscustomobject]@{
            Valid = $true
            SnapshotExecutionId = $stateSnapshotExecutionId
            AttemptCount = $stateAttemptCount
            Status = $stateStatus
        }
    }
    catch {
        Write-Log "Unable to read valid deployment retry state from [$DeploymentRetryStateFile]: $($_.Exception.Message)" "ERROR"
        return [pscustomobject]@{
            Valid = $false
            SnapshotExecutionId = ""
            AttemptCount = 0
        }
    }
}

function Test-DeploymentRetryAllowed {
    param(
        [Parameter(Mandatory)][string]$TargetSnapshotExecutionId,
        [bool]$ForceRunOverride = $false
    )

    $retryState = Get-DeploymentRetryState
    $decision = Get-HPDCFDeploymentRetryDecision `
        -SnapshotExecutionId $TargetSnapshotExecutionId `
        -RetrySnapshotExecutionId $retryState.SnapshotExecutionId `
        -AttemptCount $retryState.AttemptCount `
        -RetryStateValid $retryState.Valid `
        -ForceRun $ForceRunOverride `
        -MaximumAttempts $MaximumDeploymentAttempts

    if (-not $decision.Allowed) {
        if ($decision.Reason -eq 'RetryLimitReached') {
            Write-Log "Snapshot [$TargetSnapshotExecutionId] has used all [$MaximumDeploymentAttempts] permitted DriverDeployment attempts. Automatic retry is blocked; use an explicit ForceRun or evaluate a new snapshot." "ERROR"
        }
        else {
            Write-Log "Deployment retry state is invalid. Automatic deployment is blocked until an administrator repairs the state or uses ForceRun." "ERROR"
        }

        return $decision
    }

    if ($ForceRunOverride) {
        Write-Log "ForceRun override is enabled for snapshot [$TargetSnapshotExecutionId]; the automatic retry cap will not block this administrative run." "WARNING"
    }

    return $decision
}

function Get-LatestSnapshot {
    param(
        [string]$SnapshotExecutionId
    )

    $markers = @(
        Get-ChildItem -LiteralPath $SnapshotFolder -Filter "Evaluation-*.success" `
            -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending
    )

    foreach ($marker in $markers) {
        $base = $marker.Name -replace '\.success$',''
        $manifestPath = Join-Path $SnapshotFolder "$base.manifest.json"
        $spListPath = Join-Path $SnapshotFolder "$base.splist.txt"
        if (-not (Test-Path $manifestPath) -or -not (Test-Path $spListPath)) { continue }

        try {
            $manifest = Get-Content $manifestPath -Raw | ConvertFrom-Json
            if ([string]::IsNullOrWhiteSpace([string]$manifest.ExecutionId)) { continue }
            if (
                -not [string]::IsNullOrWhiteSpace($SnapshotExecutionId) -and
                [string]$manifest.ExecutionId -ne $SnapshotExecutionId
            ) { continue }

            $markerMap = @{}
            foreach ($line in Get-Content $marker.FullName) {
                if ($line -match '^(?<k>[^=]+)=(?<v>.*)$') { $markerMap[$Matches.k]=$Matches.v }
            }
            if ($markerMap.ContainsKey("ExecutionId") -and
                $markerMap["ExecutionId"] -ne [string]$manifest.ExecutionId) { continue }

            $spList = @(Get-Content $spListPath | ForEach-Object {$_.Trim()} | Where-Object {$_ -match '^\d+$'})
            $manifestSP = @($manifest.SoftPaqs | ForEach-Object {[string]$_})
            if (($spList -join ',') -ne ($manifestSP -join ',')) { continue }

            return [pscustomobject]@{
                Manifest=$manifest
                ManifestPath=$manifestPath
                SPListPath=$spListPath
                SoftPaqs=$spList
            }
        } catch {
            Write-Log "Skipping unreadable or corrupted snapshot candidate [$($marker.Name)]: $($_.Exception.Message)" "WARNING"
            continue
        }
    }
    return $null
}


function Get-DeploymentActiveCreatedAt {
    if (-not (Test-Path -LiteralPath $ActiveFlagFile -PathType Leaf)) {
        return ''
    }

    foreach ($line in Get-Content -LiteralPath $ActiveFlagFile -ErrorAction Stop) {
        if ($line -match '^CreatedAt=(?<Value>.*)$') {
            return [string]$Matches.Value
        }
    }

    return ''
}

function Write-Request([string]$Mode,[string]$SnapshotId,[string]$SPListPath,[string]$CreatedAt = "") {
    if (-not (Test-Path -LiteralPath $DeploymentFolder -PathType Container)) {
        New-Item -Path $DeploymentFolder -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    if ([string]::IsNullOrWhiteSpace($CreatedAt)) {
        $CreatedAt = (Get-Date).ToString("o")
    }

    $request = [ordered]@{
        CreatedAt=$CreatedAt
        ExecutionId=$ExecutionId
        ComponentVersion=$ComponentVersion
        Mode=$Mode
        SnapshotExecutionId=$SnapshotId
        SPListPath=$SPListPath
    }
    $tmp="$RequestFile.tmp"
    $request | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item $tmp $RequestFile -Force
}


function Set-ActiveFlag([string]$Mode,[string]$SnapshotId) {
    if (-not (Test-Path -LiteralPath $DeploymentFolder -PathType Container)) {
        New-Item -Path $DeploymentFolder -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    if (Test-Path -LiteralPath $ActiveFlagFile) {
        throw "Deployment ownership flag already exists: $ActiveFlagFile"
    }

    $flag = @(
        "ExecutionId=$ExecutionId"
        "SnapshotExecutionId=$SnapshotId"
        "Mode=$Mode"
        "CreatedAt=$((Get-Date).ToString('o'))"
    )

    $temp = "$ActiveFlagFile.tmp"
    $flag | Set-Content -LiteralPath $temp -Encoding UTF8

    try {
        Move-Item -LiteralPath $temp -Destination $ActiveFlagFile -ErrorAction Stop
    }
    catch {
        Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
        throw
    }

    Write-Log "Deployment ownership flag created: [$ActiveFlagFile]"
}

function Remove-ActiveFlagAfterLaunchFailure {
    if (Test-Path -LiteralPath $ActiveFlagFile) {
        Remove-Item -LiteralPath $ActiveFlagFile -Force -ErrorAction SilentlyContinue
        Write-Log "Deployment ownership flag removed because PSADT could not be started." "WARNING"
    }
}

function Start-Deployment([string]$Command,[string]$Arguments) {
    if (-not (Test-Path -LiteralPath $Command -PathType Leaf)) {
        throw "Deployment command not found: $Command"
    }

    Write-Log "Starting PSADT deployment: [$Command] [$Arguments]"
    Start-Process -FilePath $Command -ArgumentList $Arguments -ErrorAction Stop | Out-Null
    Write-Log "PSADT process started successfully."
}

function Get-DriverDeploymentMetadata {
    if (-not (Test-Path -LiteralPath $DriverDeploymentScript -PathType Leaf)) {
        throw "DriverDeployment PSADT script was not found: $DriverDeploymentScript"
    }

    $content = Get-Content -LiteralPath $DriverDeploymentScript -Raw -ErrorAction Stop
    $metadata = [ordered]@{}

    foreach ($name in @("AppVendor","AppName","AppVersion","AppArch","AppLang","AppRevision")) {
        $pattern = "(?m)^\s*" + [regex]::Escape($name) + "\s*=\s*(['""])(.*?)\1\s*$"
        $matches = [regex]::Matches($content, $pattern)

        if ($matches.Count -ne 1) {
            throw "Unable to resolve DriverDeployment metadata [$name] uniquely from: $DriverDeploymentScript"
        }

        $metadata[$name] = $matches[0].Groups[2].Value
    }

    return [pscustomobject]$metadata
}


function Get-DriverDeploymentInstallName {
    param(
        [Parameter(Mandatory)]
        [psobject]$Metadata
    )

    $parts = @(
        [string]$Metadata.AppVendor
        [string]$Metadata.AppName
        [string]$Metadata.AppVersion
        [string]$Metadata.AppArch
        [string]$Metadata.AppLang
        [string]$Metadata.AppRevision
    )

    $normalized = @(
        $parts |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
            ForEach-Object { ($_ -replace '\s', '') }
    )

    if ($normalized.Count -eq 0) {
        throw "Unable to generate DriverDeployment PSADT InstallName from metadata."
    }

    return ($normalized -join "_")
}


function Test-SnapshotDeployed {
    param(
        [Parameter(Mandatory)]
        [string]$SnapshotExecutionId
    )

    if ([string]::IsNullOrWhiteSpace($SnapshotExecutionId)) {
        return $false
    }

    foreach ($manifestFile in @(
        Get-ChildItem `
            -LiteralPath $SnapshotFolder `
            -Filter "Evaluation-*.manifest.json" `
            -File `
            -ErrorAction SilentlyContinue
    )) {
        try {
            $manifest =
                Get-Content -LiteralPath $manifestFile.FullName -Raw -ErrorAction Stop |
                ConvertFrom-Json -ErrorAction Stop

            if ([string]$manifest.ExecutionId -ne $SnapshotExecutionId) {
                continue
            }

            $deployedMarkerPath =
                $manifestFile.FullName -replace '\.manifest\.json$', '.deployed'

            if (-not (Test-Path -LiteralPath $deployedMarkerPath -PathType Leaf)) {
                return $false
            }

            $deployedMarker = @{}

            foreach ($line in Get-Content -LiteralPath $deployedMarkerPath -ErrorAction Stop) {
                if ($line -match '^(?<k>[^=]+)=(?<v>.*)$') {
                    $deployedMarker[$Matches.k] = $Matches.v
                }
            }

            return (
                $deployedMarker.ContainsKey("SnapshotExecutionId") -and
                $deployedMarker["SnapshotExecutionId"] -eq $SnapshotExecutionId
            )
        }
        catch {
            Write-Log "Unable to validate deployed state for snapshot [$SnapshotExecutionId]: $($_.Exception.Message)" "WARNING"
            return $false
        }
    }

    return $false
}


function Get-DriverDeploymentDeferState {
    $metadata = Get-DriverDeploymentMetadata
    $installName = Get-DriverDeploymentInstallName -Metadata $metadata
    $deferKey = Join-Path -Path $PSADTDeferHistoryPath -ChildPath $installName
    $present = Test-Path -LiteralPath $deferKey -PathType Container
    $timesRemaining = $null

    if ($present) {
        $deferObject = Get-ItemProperty -LiteralPath $deferKey -ErrorAction Stop
        $property = $deferObject.PSObject.Properties["DeferTimesRemaining"]

        if ($null -ne $property) {
            $timesRemaining = $property.Value
        }
    }

    return [pscustomobject]@{
        InstallName = $installName
        RegistryPath = $deferKey
        Present = $present
        DeferTimesRemaining = $timesRemaining
    }
}


function Test-HPConnectivity {
    try {
        Write-Log "Checking HP connectivity: [$ConnectivityProbeUri]"
        $response = Invoke-WebRequest `
            -Uri $ConnectivityProbeUri `
            -Method Head `
            -TimeoutSec $ConnectivityProbeTimeoutSeconds `
            -UseBasicParsing `
            -ErrorAction Stop
        Write-Log "HP connectivity check succeeded. HTTP status: [$($response.StatusCode)]"
        return $true
    }
    catch {
        Write-Log "HP connectivity check failed: [$($_.Exception.Message)]" "WARNING"
        return $false
    }
}


function Test-PSADTBusy {
    try {
        $processes = @(
            Get-CimInstance `
                -ClassName Win32_Process `
                -Filter "Name = 'Invoke-AppDeployToolkit.exe' OR Name = 'powershell.exe' OR Name = 'pwsh.exe'" `
                -ErrorAction Stop |
                Where-Object {
                    $_.Name -ieq "Invoke-AppDeployToolkit.exe" -or
                    (
                        $_.Name -in @("powershell.exe","pwsh.exe") -and
                        -not [string]::IsNullOrWhiteSpace([string]$_.CommandLine) -and
                        $_.CommandLine -match 'Invoke-AppDeployToolkit\.ps1'
                    )
                }
        )
    }
    catch {
        throw "Unable to determine global PSADT process state: $($_.Exception.Message)"
    }

    if ($processes.Count -gt 0) {
        foreach ($process in $processes) {
            Write-Log "Active PSADT process detected. PID=[$($process.ProcessId)] Name=[$($process.Name)]" "WARNING"
        }
        return $true
    }

    return $false
}


function Get-DriverDeploymentNamespacePrefix {
    $metadata = Get-DriverDeploymentMetadata
    $vendor = ([string]$metadata.AppVendor -replace '\s','')
    $name = ([string]$metadata.AppName -replace '\s','')

    if ([string]::IsNullOrWhiteSpace($vendor) -or [string]::IsNullOrWhiteSpace($name)) {
        throw "Unable to generate DriverDeployment PSADT namespace prefix from metadata."
    }

    return "${vendor}_${name}_"
}


function Clear-ForceAllPendingState {
    Write-Log "ForceAll succeeded. Clearing previous HP-DCF evaluation and deployment state."

    $snapshotPatterns = @(
        "Evaluation-*.manifest.json",
        "Evaluation-*.splist.txt",
        "Evaluation-*.success",
        "Evaluation-*.failed",
        "Evaluation-*.deployed"
    )

    foreach ($pattern in $snapshotPatterns) {
        foreach ($file in @(Get-ChildItem -LiteralPath $SnapshotFolder -Filter $pattern -File -ErrorAction SilentlyContinue)) {
            Write-Log "Removing obsolete evaluation snapshot artifact: [$($file.FullName)]"
            Remove-Item -LiteralPath $file.FullName -Force -ErrorAction Stop
        }
    }

    foreach ($file in @($RequestFile,$DeploymentSPListFile,$ActiveFlagFile,$ForceAllSPListFile)) {
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            Write-Log "Removing obsolete transient state: [$file]"
            Remove-Item -LiteralPath $file -Force -ErrorAction Stop
        }
    }

    $prefix = Get-DriverDeploymentNamespacePrefix
    Write-Log "DriverDeployment PSADT defer namespace prefix: [$prefix]"

    if (Test-Path -LiteralPath $PSADTDeferHistoryPath -PathType Container) {
        foreach ($key in @(Get-ChildItem -LiteralPath $PSADTDeferHistoryPath -ErrorAction Stop)) {
            if ($key.PSChildName.StartsWith($prefix,[System.StringComparison]::OrdinalIgnoreCase)) {
                Write-Log "Removing HP-DCF DriverDeployment PSADT defer state: [$($key.PSPath)]"
                Remove-Item -LiteralPath $key.PSPath -Recurse -Force -ErrorAction Stop
            }
        }
    }

    Write-Log "ForceAll pending-state cleanup completed successfully."
}


function Get-DeferredRequestCreatedAt {
    param([object]$Request)

    if ($null -ne $Request) {
        $createdAtProperty = $Request.PSObject.Properties["CreatedAt"]
        if ($null -ne $createdAtProperty) {
            $createdAt = [string]$createdAtProperty.Value
            $parsedCreatedAt = [datetimeoffset]::MinValue
            if ([datetimeoffset]::TryParse(
                $createdAt,
                [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::None,
                [ref]$parsedCreatedAt
            )) {
                return $createdAt
            }
        }
    }

    $activeFlagCreatedAt = Get-DeploymentActiveCreatedAt
    $parsedActiveFlagCreatedAt = [datetimeoffset]::MinValue
    if ([datetimeoffset]::TryParse(
        $activeFlagCreatedAt,
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::None,
        [ref]$parsedActiveFlagCreatedAt
    )) {
        return $activeFlagCreatedAt
    }

    if (Test-Path -LiteralPath $RequestFile -PathType Leaf) {
        return (Get-Item -LiteralPath $RequestFile -ErrorAction Stop).LastWriteTimeUtc.ToString("o")
    }

    return ""
}


function Get-DeferredSnapshotRecoveryDecision {
    param(
        [Parameter(Mandatory)]
        [object]$DeferState,

        [object]$Request,

        [Parameter(Mandatory)]
        [bool]$PSADTBusy,

        [Parameter(Mandatory)]
        [bool]$SnapshotAvailable
    )

    $createdAt = Get-DeferredRequestCreatedAt -Request $Request
    $decisionParameters = @{
        CreatedAt = $createdAt
        DeferStatePresent = [bool]$DeferState.Present
        PSADTBusy = $PSADTBusy
        SnapshotAvailable = $SnapshotAvailable
        StaleAfterHours = $DeferredSnapshotRecoveryAfterHours
    }

    return Get-HPDCFDeferredSnapshotRecoveryDecision @decisionParameters
}


function Clear-DriverDeploymentDeferredState {
    param(
        [Parameter(Mandatory)]
        [object]$DeferState,

        [Parameter(Mandatory)]
        [string]$Reason
    )

    Write-Log "Clearing deferred DriverDeployment state. Reason: [$Reason]." "WARNING"

    if (Test-Path -LiteralPath $DeferState.RegistryPath -PathType Container) {
        Write-Log "Removing stale DriverDeployment PSADT defer state: [$($DeferState.RegistryPath)]" "WARNING"
        Remove-Item -LiteralPath $DeferState.RegistryPath -Recurse -Force -ErrorAction Stop
    }

    foreach ($file in @(
        $RequestFile,
        $DeploymentSPListFile,
        $ActiveFlagFile,
        "$RequestFile.tmp",
        "$DeploymentSPListFile.tmp",
        "$ActiveFlagFile.tmp"
    )) {
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            Write-Log "Removing stale deferred deployment handoff state: [$file]" "WARNING"
            Remove-Item -LiteralPath $file -Force -ErrorAction Stop
        }
    }
}

function Get-ForceAllHPIAPreflight {
    Write-Log "ForceAll HPIA preflight starting."
    Write-Log "HPIA executable: [$HPIACommand]"
    Write-Log "HPIA preflight arguments: [$HPIAForceAllPreflightArguments]"

    $reportsBefore = Get-HPDCFHPIAJsonReportState -ReportFolder $IAReportFolder

    $processExitCode = Invoke-HPDCFProcessWithTimeout `
        -FilePath $HPIACommand `
        -ArgumentList $HPIAForceAllPreflightArguments `
        -TimeoutSeconds ($HPIATimeoutMinutes * 60) `
        -WindowStyle Hidden `
        -LogAction {
            param($Message, $Level)
            $LogParameters = @{ Message = $Message }
            if ($null -ne $Level) { $LogParameters.Level = $Level }
            Write-Log @LogParameters
        }

    Write-Log "ForceAll HPIA preflight process finished with exit code [$processExitCode]."

    $selectedReport = Find-HPDCFLatestHPIAReport `
        -ReportFolder $IAReportFolder `
        -ReportsBefore $reportsBefore `
        -LogAction {
            param($Message, $Level)
            $LogParameters = @{ Message = $Message }
            if ($null -ne $Level) { $LogParameters.Level = $Level }
            Write-Log @LogParameters
        }

    if ($null -eq $selectedReport) {
        throw "ForceAll preflight failed: no new or modified HPIA JSON report could be validated."
    }

    $reportPath = $selectedReport.File.FullName
    $reportJson = $selectedReport.Content

    $reportExitCode =
        [int]$reportJson.HPIA.ExitCode

    $reportStatus =
        [string]$reportJson.HPIA.LastOperationStatus

    $reportOperation =
        [string]$reportJson.HPIA.HPIAOperation

    Write-Log "ForceAll preflight report: [$reportPath]"
    Write-Log "ForceAll preflight JSON ExitCode: [$reportExitCode]"
    Write-Log "ForceAll preflight JSON HPIAOperation: [$reportOperation]"
    Write-Log "ForceAll preflight JSON LastOperationStatus: [$reportStatus]"

    if ($processExitCode -eq 4104 -or $reportExitCode -eq 4104) {
        throw "ForceAllGenericOSReference: HPIA preflight used a generic OS reference [4104]. Remediation is blocked because HP-DCF does not deploy recommendations produced without a supported platform/OS reference."
    }

    $acceptedPreflightExitCodes = @(0, 256, 257)

    if ($processExitCode -notin $acceptedPreflightExitCodes) {
        throw "ForceAll HPIA preflight failed with process exit code [$processExitCode]."
    }

    if ($reportExitCode -notin $acceptedPreflightExitCodes) {
        throw "ForceAll HPIA preflight JSON report indicates failure with exit code [$reportExitCode]."
    }

    if ($reportStatus -ne "Success") {
        throw "ForceAll HPIA preflight JSON status [$reportStatus] is not [Success]."
    }

    $expectedPreflightOperation =
        "Analyze Action List"

    if ($reportOperation -ne $expectedPreflightOperation) {
        throw "ForceAll HPIA preflight returned unexpected operation [$reportOperation]. Expected [$expectedPreflightOperation]."
    }

    $detectedRecommendations =
        if ($null -eq $reportJson.HPIA.Recommendations) {
            @()
        }
        else {
            @($reportJson.HPIA.Recommendations)
        }

    $recommendations = @()

    foreach ($recommendation in $detectedRecommendations) {
        $softPaqId =
            [string]$recommendation.SoftPaqID

        $ssmCompliant =
            [string]$recommendation.SSMCompliant

        if ($ssmCompliant -ne "True") {
            Write-Log `
                "ForceAll preflight excluded non-SSM-compliant recommendation: [$softPaqId] [$([string]$recommendation.Name)] [SSMCompliant=$ssmCompliant]" `
                "WARNING"

            continue
        }

        $recommendations += $recommendation
    }

    $softPaqNumbers = @(
        foreach ($recommendation in $recommendations) {
            $softPaqId =
                [string]$recommendation.SoftPaqID

            if ([string]::IsNullOrWhiteSpace($softPaqId)) {
                continue
            }

            $rawNumber =
                $softPaqId -replace '^(?i)sp', ''

            if ($rawNumber -match '^\d+$') {
                $rawNumber
            }
        }
    )

    if ($recommendations.Count -ne $softPaqNumbers.Count) {
        throw "ForceAll preflight recommendation count [$($recommendations.Count)] does not match valid SoftPaq number count [$($softPaqNumbers.Count)]."
    }

    $uniqueSoftPaqNumbers =
        @($softPaqNumbers | Select-Object -Unique)

    if ($uniqueSoftPaqNumbers.Count -ne $recommendations.Count) {
        throw "ForceAll preflight detected duplicate SoftPaq IDs."
    }

    Write-Log "ForceAll preflight detected recommendation count: [$($detectedRecommendations.Count)]"
    Write-Log "ForceAll preflight deployable recommendation count: [$($uniqueSoftPaqNumbers.Count)]"

    return [PSCustomObject]@{
        ProcessExitCode     = $processExitCode
        ReportExitCode      = $reportExitCode
        ReportPath          = $reportPath
        SoftPaqs            = @($uniqueSoftPaqNumbers)
        RecommendationCount = $uniqueSoftPaqNumbers.Count
    }
}

function Set-ForceAllSPList {
    param(
        [Parameter(Mandatory)]
        [string[]]$SoftPaqs
    )

    if (-not (Test-Path -LiteralPath $ForceAllFolder -PathType Container)) {
        New-Item `
            -Path $ForceAllFolder `
            -ItemType Directory `
            -Force `
            -ErrorAction Stop |
            Out-Null

        Write-Log "Created ForceAll transient folder: [$ForceAllFolder]"
    }

    if (Test-Path -LiteralPath $ForceAllSPListFile -PathType Leaf) {
        Remove-Item `
            -LiteralPath $ForceAllSPListFile `
            -Force `
            -ErrorAction Stop
    }

    $SoftPaqs |
        Set-Content `
            -LiteralPath $ForceAllSPListFile `
            -Encoding ASCII `
            -ErrorAction Stop

    $writtenSoftPaqs = @(
        Get-Content `
            -LiteralPath $ForceAllSPListFile `
            -ErrorAction Stop |
        ForEach-Object { $_.Trim() } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )

    if ($writtenSoftPaqs.Count -ne $SoftPaqs.Count) {
        throw "ForceAll SPList validation failed. Expected [$($SoftPaqs.Count)] entries, found [$($writtenSoftPaqs.Count)]."
    }

    $invalidEntries =
        @($writtenSoftPaqs | Where-Object { $_ -notmatch '^\d+$' })

    if ($invalidEntries.Count -gt 0) {
        throw "ForceAll SPList contains invalid entries: [$($invalidEntries -join ', ')]."
    }

    Write-Log "ForceAll transient SPList created: [$ForceAllSPListFile]"
    Write-Log "ForceAll transient SPList SoftPaqs: [$($writtenSoftPaqs -join ',')]"
}

function Start-ForceAllHPIARemediation {
    Invoke-HPDCFHPIAInstallOrUpdate -LogAction {
        param($Message, $Level)
        $LogParameters = @{ Message = $Message }
        if ($null -ne $Level) { $LogParameters.Level = $Level }
        Write-Log @LogParameters
    }

    if (-not (Test-Path -LiteralPath $HPIACommand -PathType Leaf)) {
        throw "HP Image Assistant was not found: $HPIACommand"
    }

    $HPIAVersion = (
        Get-Item -LiteralPath $HPIACommand -ErrorAction Stop
    ).VersionInfo.FileVersion

    if ([string]::IsNullOrWhiteSpace($HPIAVersion)) {
        $HPIAVersion = "Unknown"
    }

    Write-Log "ForceAll HP Image Assistant version: [$HPIAVersion]"
    Write-Log "PSADT is bypassed for ForceAll."

    $preflight =
        Get-ForceAllHPIAPreflight

    $script:EffectiveSoftPaqCount =
        $preflight.RecommendationCount

    if ($preflight.RecommendationCount -eq 0) {
        Write-Log "ForceAll preflight found no deployable recommendations. No remediation required."
        return 256
    }

    Set-ForceAllSPList `
        -SoftPaqs $preflight.SoftPaqs

    Write-Log "ForceAll HPIA remediation starting from validated transient SPList."
    Write-Log "HPIA executable: [$HPIACommand]"
    Write-Log "HPIA install arguments: [$HPIAForceAllInstallArguments]"

    $exitCode = Invoke-HPDCFProcessWithTimeout `
        -FilePath $HPIACommand `
        -ArgumentList $HPIAForceAllInstallArguments `
        -TimeoutSeconds ($HPIATimeoutMinutes * 60) `
        -WindowStyle Hidden `
        -LogAction {
            param($Message, $Level)
            $LogParameters = @{ Message = $Message }
            if ($null -ne $Level) { $LogParameters.Level = $Level }
            Write-Log @LogParameters
        }

    Write-Log "ForceAll HPIA remediation process finished with exit code [$exitCode]."

    switch ($exitCode) {
        0 {
            Write-Log "ForceAll HPIA remediation completed successfully."
        }

        256 {
            Write-Log "ForceAll HPIA remediation completed with no applicable recommendations."
        }

        1641 {
            Write-Log "ForceAll HPIA remediation completed successfully and initiated a restart." "WARNING"
        }

        3010 {
            Write-Log "ForceAll HPIA remediation completed successfully and a restart is required." "WARNING"
        }

        3020 {
            throw "ForceAll HPIA remediation failed: one or more SoftPaq installations failed. Exit code [3020]."
        }

        4098 {
            throw "ForceAll HPIA remediation failed: no internet connection. Exit code [4098]."
        }

        4099 {
            throw "ForceAll HPIA remediation failed: invalid SoftPaq number in transient SPList. Exit code [4099]."
        }

        4104 {
            throw "ForceAllGenericOSReference: HPIA reported generic OS reference exit code [4104] during SPList remediation. Remediation result is not accepted as successful."
        }

        default {
            throw "ForceAll HPIA remediation failed with exit code [$exitCode]."
        }
    }

    return $exitCode
}


try {
    if ($ForceRun -and $ForceAll) { throw "-ForceRun and -ForceAll cannot be combined." }

    $Mutex = New-Object System.Threading.Mutex(
        $false,
        $HPIAExecutionMutexName
    )

    try {
        $MutexAcquired = $Mutex.WaitOne(0)
    }
    catch [System.Threading.AbandonedMutexException] {
        $MutexAcquired = $true
        Write-Log "The shared HPIA execution mutex was abandoned by a previous process; continuing with recovery ownership." "WARNING"
    }

    if (-not $MutexAcquired) {
        $Reason = "HPIAExecutionBusy"
        Write-Log "Another HP-DCF component is using HPIA. DriverDeployer will retry on a later execution." "WARNING"
        return
    }

    $fw = Get-RegObject $FrameworkRegistryPath
    $cfg = Get-RegObject $ComponentRegistryPath
    $fwEnabled = Get-Enabled $fw "Framework" $DefaultFrameworkEnabled
    $deployerEnabled = Get-Enabled $cfg "DriverDeployer" $DefaultDeployerEnabled

    $ring=$DefaultRing
    $broadDelay=$DefaultBroadDelayDays
    $command=$DeploymentCommand
    $arguments=$DeploymentArguments

    if ($null -ne $cfg) {
        $RegistryRing = Get-OptionalRegistryValue -Object $cfg -Name "Ring"
        $RegistryBroadDelayDays = Get-OptionalRegistryValue -Object $cfg -Name "BroadDelayDays"
        if ($null -ne $RegistryRing -and -not [string]::IsNullOrWhiteSpace([string]$RegistryRing)) {
            $ring=[string]$RegistryRing
        }
        if ($null -ne $RegistryBroadDelayDays) {
            $broadDelay=[int]$RegistryBroadDelayDays
        }
    }

    if ($ring -notin @("Pilot","Broad")) { throw "Ring must be Pilot or Broad." }
    if ($broadDelay -lt 0 -or $broadDelay -gt 365) { throw "BroadDelayDays must be 0..365." }

    $mode = if ($ForceAll) {"ForceAll"} elseif ($ForceRun) {"ForceRun"} else {"Normal"}
    Write-Log "$FrameworkName / $ScriptName started."
    Write-Log "Component version: [$ComponentVersion]"
    Write-Log "Execution ID: [$ExecutionId]"
    Write-Log "Execution mode: [$mode]"
    Write-Log "Framework enabled: [$fwEnabled]"
    Write-Log "DriverDeployer enabled: [$deployerEnabled]"
    Write-Log "Ring: [$ring]"
    if ($ring -eq "Pilot") {
        Write-Log "Deployment delay: [None - Pilot deployments are immediately eligible.]"
    }
    else {
        Write-Log "Broad deployment delay: [$broadDelay] day(s)."
    }

    $deferState = Get-DriverDeploymentDeferState
    Write-Log "DriverDeployment InstallName: [$($deferState.InstallName)]"
    Write-Log "DriverDeployment defer state: [$($deferState.Present)]"

    if ($deferState.Present) {
        Write-Log "DriverDeployment DeferTimesRemaining: [$($deferState.DeferTimesRemaining)]"
    }

    if (-not $ForceRun -and -not $ForceAll) {
        if (-not $fwEnabled) { $Reason="FrameworkDisabled"; Write-Log "Framework disabled. No action."; return }
        if (-not $deployerEnabled) { $Reason="DriverDeployerDisabled"; Write-Log "DriverDeployer disabled. No action."; return }
    }

    if ($ForceAll -and $deferState.Present) {
        $Reason = "DeferredDeploymentActive"
        Write-Log "A deferred DriverDeployment is active. ForceAll will not run concurrently with that deployment." "WARNING"
        return
    }

    if ((-not $ForceAll) -and $deferState.Present) {
        Write-Log "Deferred DriverDeployment detected."

        $deferredSnapshotExecutionId = ""
        $deferredRequest = $null

        if (Test-Path -LiteralPath $RequestFile -PathType Leaf) {
            try {
                $deferredRequest =
                    Get-Content -LiteralPath $RequestFile -Raw -ErrorAction Stop |
                    ConvertFrom-Json -ErrorAction Stop

                $deferredSnapshotExecutionId =
                    [string]$deferredRequest.SnapshotExecutionId
            }
            catch {
                Write-Log "Unable to read deferred deployment request: $($_.Exception.Message)" "WARNING"
            }
        }

        if (Test-PSADTBusy) {
            $Reason = "PSADTBusy"
            Write-Log "Another PSADT deployment is active. Deferred DriverDeployment recovery will wait for a later execution." "WARNING"
            return
        }
        if ([string]::IsNullOrWhiteSpace($deferredSnapshotExecutionId)) {
            $recoveryDecision = Get-DeferredSnapshotRecoveryDecision -DeferState $deferState -Request $deferredRequest -PSADTBusy $false -SnapshotAvailable $false

            if ($recoveryDecision.Recover) {
                Clear-DriverDeploymentDeferredState -DeferState $deferState -Reason $recoveryDecision.Reason
                $Reason = "DeferredSnapshotExpired"
                return
            }

            $Reason = "DeferredSnapshotUnavailable"
            Write-Log "Deferred deployment request does not identify a source snapshot. Recovery decision: [$($recoveryDecision.Reason)]. Leaving the defer state in place." "ERROR"
            return
        }

        if (
            (Test-SnapshotDeployed -SnapshotExecutionId $deferredSnapshotExecutionId)
        ) {
            $SnapshotExecutionId = $deferredSnapshotExecutionId

            Write-Log "Deferred DriverDeployment belongs to a snapshot that has already been deployed successfully. Clearing stale deferred state."

            if (Test-Path -LiteralPath $deferState.RegistryPath -PathType Container) {
                Write-Log "Removing stale DriverDeployment PSADT defer state: [$($deferState.RegistryPath)]"
                Remove-Item `
                    -LiteralPath $deferState.RegistryPath `
                    -Recurse `
                    -Force `
                    -ErrorAction Stop
            }

            foreach ($file in @(
                $RequestFile,
                $DeploymentSPListFile,
                $ActiveFlagFile,
                "$RequestFile.tmp",
                "$DeploymentSPListFile.tmp",
                "$ActiveFlagFile.tmp"
            )) {
                if (Test-Path -LiteralPath $file -PathType Leaf) {
                    Write-Log "Removing stale deployment handoff state: [$file]"
                    Remove-Item `
                        -LiteralPath $file `
                        -Force `
                        -ErrorAction Stop
                }
            }

            $Reason = "AlreadyDeployed"
            Write-Log "Stale deferred deployment state cleared. No action."
            return
        }

        Write-Log "Deferred deployment resume takes precedence over snapshot selection."


        $deferredSnapshot = Get-LatestSnapshot -SnapshotExecutionId $deferredSnapshotExecutionId
        if ($null -eq $deferredSnapshot) {
            $recoveryDecision = Get-DeferredSnapshotRecoveryDecision -DeferState $deferState -Request $deferredRequest -PSADTBusy $false -SnapshotAvailable $false

            if ($recoveryDecision.Recover) {
                Write-Log "Frozen source snapshot [$deferredSnapshotExecutionId] is unavailable after [$([math]::Round($recoveryDecision.Age.TotalHours,2))] hour(s) without a running PSADT process."
                Clear-DriverDeploymentDeferredState -DeferState $deferState -Reason $recoveryDecision.Reason
                $Reason = "DeferredSnapshotExpired"
                return
            }

            $Reason = "DeferredSnapshotUnavailable"
            Write-Log "The frozen source snapshot for deferred execution [$deferredSnapshotExecutionId] is missing or invalid. Recovery decision: [$($recoveryDecision.Reason)]. Leaving the defer state in place." "ERROR"
            return
        }

        $rawExclusions = Get-OptionalRegistryValue -Object $fw -Name "ExcludeSoftPaqs"
        $exclusions = @(
            ConvertTo-HPDCFExcludedSoftPaqs `
                -Value $rawExclusions `
                -DefaultValue $DefaultExcludeSoftPaqs
        )

        $effective = @(
            Get-HPDCFDeployableSoftPaqs `
                -SoftPaqs $deferredSnapshot.SoftPaqs `
                -ExcludedSoftPaqs $exclusions
        )

        $SnapshotExecutionId = $deferredSnapshotExecutionId
        $deferredForceRunOverride = (
            $ForceRun -or
            [string]$deferredRequest.Mode -eq 'ForceRun'
        )
        $deferredRetryDecision = Test-DeploymentRetryAllowed `
            -TargetSnapshotExecutionId $SnapshotExecutionId `
            -ForceRunOverride $deferredForceRunOverride
        if (-not $deferredRetryDecision.Allowed) {
            $Reason = $deferredRetryDecision.Reason
            if ($Reason -eq 'RetryLimitReached') {
                Clear-DriverDeploymentDeferredState `
                    -DeferState $deferState `
                    -Reason 'DeploymentRetryLimitReached'
                $Reason = 'DeploymentRetryLimitReached'
                Write-Log "Cleared stale deferred state after the automatic attempt limit was reached; a later snapshot may be considered." "WARNING"
            }
            return
        }

        $EffectiveSoftPaqCount = $effective.Count
        Write-Log "Deferred source snapshot SoftPaq count: [$($deferredSnapshot.SoftPaqs.Count)]"
        Write-Log "Current Framework ExcludeSoftPaqs: [$($exclusions -join ',')]"
        Write-Log "Deferred resume SoftPaq count after exclusions: [$EffectiveSoftPaqCount]"

        if ($EffectiveSoftPaqCount -eq 0) {
            Write-Log "All SoftPaqs in the deferred snapshot are currently excluded. Clearing defer and handoff state without writing a deployed marker." "WARNING"

            if (Test-Path -LiteralPath $deferState.RegistryPath -PathType Container) {
                Remove-Item `
                    -LiteralPath $deferState.RegistryPath `
                    -Recurse `
                    -Force `
                    -ErrorAction Stop
            }

            foreach ($file in @(
                $RequestFile,
                $DeploymentSPListFile,
                $ActiveFlagFile,
                "$RequestFile.tmp",
                "$DeploymentSPListFile.tmp",
                "$ActiveFlagFile.tmp"
            )) {
                if (Test-Path -LiteralPath $file -PathType Leaf) {
                    Remove-Item -LiteralPath $file -Force -ErrorAction Stop
                }
            }

            $Reason = "NoApplicableSoftPaqs"
            Write-Log "Deferred deployment state cleared because no applicable SoftPaqs remain."
            return
        }

        $temporarySPListPath = "$DeploymentSPListFile.tmp"
        $effective |
            Set-Content -LiteralPath $temporarySPListPath -Encoding ASCII -ErrorAction Stop
        Move-Item `
            -LiteralPath $temporarySPListPath `
            -Destination $DeploymentSPListFile `
            -Force `
            -ErrorAction Stop

        $requestMode = [string]$deferredRequest.Mode
        if ($requestMode -notin @("Snapshot", "ForceRun")) {
            $requestMode = "Snapshot"
        }
        Write-Request $requestMode $deferredSnapshotExecutionId $DeploymentSPListFile (Get-DeferredRequestCreatedAt -Request $deferredRequest)

        Write-Log "No active PSADT deployment detected. Resuming deferred DriverDeployment from the frozen source snapshot after applying current exclusions."
        Start-Deployment $command $arguments
        $Outcome = "Started"
        $Reason = "DeferredResume"
        return
    }

    if (Test-Path -LiteralPath $ActiveFlagFile -PathType Leaf) {
        $psadtBusy = Test-PSADTBusy
        $activeFlagCreatedAt = Get-DeploymentActiveCreatedAt
        $recoveryDecision = Get-HPDCFDeploymentActiveRecoveryDecision `
            -CreatedAt $activeFlagCreatedAt `
            -DeferStatePresent $deferState.Present `
            -PSADTBusy $psadtBusy `
            -StaleAfterHours $DeploymentActiveStaleAfterHours

        if ($recoveryDecision.Recover) {
            Write-Log "Recovering stale deployment ownership flag after [$([math]::Round($recoveryDecision.Age.TotalHours, 2))] hour(s); no defer state or PSADT process is active." "WARNING"

            foreach ($file in @(
                $RequestFile,
                $DeploymentSPListFile,
                $ActiveFlagFile,
                "$RequestFile.tmp",
                "$DeploymentSPListFile.tmp",
                "$ActiveFlagFile.tmp"
            )) {
                if (Test-Path -LiteralPath $file -PathType Leaf) {
                    Write-Log "Removing stale deployment handoff state: [$file]" "WARNING"
                    Remove-Item -LiteralPath $file -Force -ErrorAction Stop
                }
            }
        }
        else {
            $Reason = "DeploymentActive"
            Write-Log "Deployment ownership flag remains in place. Recovery decision: [$($recoveryDecision.Reason)]. No action." "WARNING"
            return
        }
    }

    if ($ForceAll) {
        if (Test-PSADTBusy) {
            $Reason = "PSADTBusy"
            Write-Log "An active PSADT deployment was detected. ForceAll will not run concurrently with that deployment." "WARNING"
            return
        }

        $forceAllExitCode = Start-ForceAllHPIARemediation
        $Outcome = "Success"
        $Reason = if ($forceAllExitCode -in @(1641,3010)) {"ForceAllRestartRequired"} elseif ($forceAllExitCode -eq 256) {"ForceAllNoRecommendations"} else {"ForceAll"}
        Clear-ForceAllPendingState
        return
    }

    $snapshot=Get-LatestSnapshot
    if ($null -eq $snapshot) { $Reason="NoValidSnapshot"; Write-Log "No valid complete Evaluation snapshot found."; return }

    $SnapshotExecutionId=[string]$snapshot.Manifest.ExecutionId
    Write-Log "Selected snapshot execution ID: [$SnapshotExecutionId]"
    Write-Log "Selected manifest: [$($snapshot.ManifestPath)]"
    Write-Log "Selected SPList: [$($snapshot.SPListPath)]"

    if (-not $ForceRun -and (Test-SnapshotDeployed -SnapshotExecutionId $SnapshotExecutionId)) {
        $Reason = "AlreadyDeployed"
        Write-Log "Selected snapshot has already been deployed successfully. No action."
        return
    }

    $retryDecision = Test-DeploymentRetryAllowed `
        -TargetSnapshotExecutionId $SnapshotExecutionId `
        -ForceRunOverride $ForceRun
    if (-not $retryDecision.Allowed) {
        $Reason = if ($retryDecision.Reason -eq 'RetryLimitReached') {
            'DeploymentRetryLimitReached'
        }
        else {
            $retryDecision.Reason
        }
        return
    }

    if ([int]$snapshot.Manifest.RecommendationCount -eq 0) {
        $Reason="NoRecommendations"
        Write-Log "Selected snapshot contains no recommendations. No action."
        return
    }

    $detectedAt=[datetimeoffset]::Parse([string]$snapshot.Manifest.Timestamp)
    $delay=if ($ring -eq "Pilot") {0} else {$broadDelay}
    $eligibleAt=$detectedAt.AddDays($delay)
    Write-Log "Ring eligible at: [$($eligibleAt.ToString('o'))]"

    if (-not $ForceRun -and [datetimeoffset]::Now -lt $eligibleAt) {
        $Reason="RingNotEligible"; Write-Log "Ring is not yet eligible. No action."; return
    }


    $rawExclusions = Get-OptionalRegistryValue -Object $fw -Name "ExcludeSoftPaqs"
    $exclusions = @(ConvertTo-HPDCFExcludedSoftPaqs -Value $rawExclusions -DefaultValue $DefaultExcludeSoftPaqs)
    Write-Log "Framework ExcludeSoftPaqs: [$($exclusions -join ',')]"
    $effective = @(
        Get-HPDCFDeployableSoftPaqs `
            -SoftPaqs $snapshot.SoftPaqs `
            -ExcludedSoftPaqs $exclusions
    )
    $EffectiveSoftPaqCount=$effective.Count
    Write-Log "Snapshot SoftPaq count: [$($snapshot.SoftPaqs.Count)]"
    Write-Log "Effective deployment SoftPaq count: [$EffectiveSoftPaqCount]"

    if ($EffectiveSoftPaqCount -eq 0) {
        $Reason="NoApplicableSoftPaqs"; Write-Log "No deployable SoftPaq remains. No action."; return
    }

    if (Test-PSADTBusy) {
        $Reason = "PSADTBusy"
        Write-Log "Another PSADT deployment is active. Deployment handoff was not created and will be retried on a later execution. No action."
        return
    }

    if (-not (Test-HPConnectivity)) {
        $Reason = "NoInternetConnection"
        Write-Log "HP connectivity is unavailable. Deployment handoff was not created and will be retried on a later execution. No action."
        return
    }

    if (-not (Test-Path -LiteralPath $DeploymentFolder -PathType Container)) {
        New-Item -Path $DeploymentFolder -ItemType Directory -Force -ErrorAction Stop | Out-Null
        Write-Log "Created deployment handoff folder: [$DeploymentFolder]"
    }

    $temporarySPListPath = "$DeploymentSPListFile.tmp"
    try {
        $effective |
            Set-Content `
                -LiteralPath $temporarySPListPath `
                -Encoding ASCII `
                -ErrorAction Stop

        Move-Item `
            -LiteralPath $temporarySPListPath `
            -Destination $DeploymentSPListFile `
            -Force `
            -ErrorAction Stop
    }
    catch {
        if (Test-Path -LiteralPath $temporarySPListPath -PathType Leaf) {
            Remove-Item -LiteralPath $temporarySPListPath -Force -ErrorAction SilentlyContinue
        }

        throw
    }
    $requestMode=if ($ForceRun) {"ForceRun"} else {"Snapshot"}
    Write-Request $requestMode $SnapshotExecutionId $DeploymentSPListFile

    Write-Log "Deployment request prepared."
    Write-Log "Deployment SPList: [$DeploymentSPListFile]"
    Write-Log "SoftPaqs represented by deployment SPList: [$($effective -join ',')]"

    Set-ActiveFlag $requestMode $SnapshotExecutionId
    try {
        Start-Deployment $command $arguments
    }
    catch {
        Remove-ActiveFlagAfterLaunchFailure
        throw
    }

    $Outcome="Started"; $Reason=if ($ForceRun) {"ForceRun"} else {"Eligible"}
}
catch {
    $Outcome="Failed"
    $Reason=$_.Exception.Message
    Write-Log $_.Exception.Message "ERROR"
}
finally {
    if ($Timer.IsRunning) {$Timer.Stop()}
    $duration=[math]::Round($Timer.Elapsed.TotalSeconds,2)
    $mode=if ($ForceAll) {"ForceAll"} elseif ($ForceRun) {"ForceRun"} else {"Normal"}
    try {
        Write-Log "SUMMARY|ExecutionId=$ExecutionId|ComponentVersion=$ComponentVersion|Mode=$mode|Outcome=$Outcome|Reason=$Reason|SnapshotExecutionId=$SnapshotExecutionId|SoftPaqs=$EffectiveSoftPaqCount|DurationSeconds=$duration"
    }
    finally {
        if ($MutexAcquired) {
            try { $Mutex.ReleaseMutex() } catch { }
        }
        if ($null -ne $Mutex) {
            $Mutex.Dispose()
        }
    }

    if ($Outcome -eq "Failed") {exit 1}
    exit 0
}
