<#

.SYNOPSIS
PSAppDeployToolkit - This script performs the installation or uninstallation of an application(s).

.DESCRIPTION
- The script is provided as a template to perform an install, uninstall, or repair of an application(s).
- The script either performs an "Install", "Uninstall", or "Repair" deployment type.
- The install deployment type is broken down into 3 main sections/phases: Pre-Install, Install, and Post-Install.

The script imports the PSAppDeployToolkit module which contains the logic and functions required to install or uninstall an application.

.PARAMETER DeploymentType
The type of deployment to perform.

.PARAMETER DeployMode
Specifies whether the installation should be run in Interactive (shows dialogs), Silent (no dialogs), NonInteractive (dialogs without prompts) mode, or Auto (shows dialogs if a user is logged on, device is not in the OOBE, and there's no running apps to close).

Silent mode is automatically set if it is detected that the process is not user interactive, no users are logged on, the device is in Autopilot mode, or there's specified processes to close that are currently running.

.PARAMETER SuppressRebootPassThru
Suppresses the 3010 return code (requires restart) from being passed back to the parent process (e.g. SCCM) if detected from an installation. If 3010 is passed back to SCCM, a reboot prompt will be triggered.

.PARAMETER TerminalServerMode
Changes to "user install mode" and back to "user execute mode" for installing/uninstalling applications for Remote Desktop Session Hosts/Citrix servers.

.PARAMETER DisableLogging
Disables logging to file for the script.

.EXAMPLE
powershell.exe -File Invoke-AppDeployToolkit.ps1

.EXAMPLE
powershell.exe -File Invoke-AppDeployToolkit.ps1 -DeployMode Silent

.EXAMPLE
powershell.exe -File Invoke-AppDeployToolkit.ps1 -DeploymentType Uninstall

.EXAMPLE
Invoke-AppDeployToolkit.exe -DeploymentType Install -DeployMode Silent

.INPUTS
None. You cannot pipe objects to this script.

.OUTPUTS
None. This script does not generate any output.

.NOTES
Toolkit Exit Code Ranges:
- 60000 - 68999: Reserved for built-in exit codes in Invoke-AppDeployToolkit.ps1, and Invoke-AppDeployToolkit.exe
- 69000 - 69999: Recommended for user customized exit codes in Invoke-AppDeployToolkit.ps1
- 70000 - 79999: Recommended for user customized exit codes in PSAppDeployToolkit.Extensions module.

.LINK
https://psappdeploytoolkit.com

#>

[CmdletBinding()]
param
(
    # Default is 'Install'.
    [Parameter(Mandatory = $false)]
    [ValidateSet('Install', 'Uninstall', 'Repair')]
    [System.String]$DeploymentType,

    # Default is 'Auto'. Don't hard-code this unless required.
    [Parameter(Mandatory = $false)]
    [ValidateSet('Auto', 'Interactive', 'NonInteractive', 'Silent')]
    [System.String]$DeployMode,

    [Parameter(Mandatory = $false)]
    [System.Management.Automation.SwitchParameter]$SuppressRebootPassThru,

    [Parameter(Mandatory = $false)]
    [System.Management.Automation.SwitchParameter]$TerminalServerMode,

    [Parameter(Mandatory = $false)]
    [System.Management.Automation.SwitchParameter]$DisableLogging
)


##================================================
## MARK: Variables
##================================================

# Zero-Config MSI support is provided when "AppName" is null or empty.
# By setting the "AppName" property, Zero-Config MSI will be disabled.
$adtSession = @{
    # App variables.
    AppVendor = 'HP'
    AppName = 'DCF DriverDeployer'
    AppVersion = '__DRIVER_DEPLOYER_VERSION__'
    AppArch = 'x86'
    AppLang = 'EN'
    AppRevision = '01'
    AppSuccessExitCodes = @(0, 256)
    AppRebootExitCodes = @(1641, 3010)
    AppProcessesToClose = @()  # Example: @('excel', @{ Name = 'winword'; Description = 'Microsoft Word' })
    AppScriptVersion = '__DRIVER_DEPLOYER_VERSION__'
    AppScriptDate = '2026-08-22'
    AppScriptAuthor = 'Zoltan Elias'
    RequireAdmin = $true

    # Install Titles (Only set here to override defaults set by the toolkit).
    InstallName = ''
    InstallTitle = ''

    # Script variables.
    DeployAppScriptFriendlyName = $MyInvocation.MyCommand.Name
    DeployAppScriptParameters = $PSBoundParameters
    DeployAppScriptVersion = '4.1.8'
}





$script:FinalExitCode = $null

# HP-DCF DriverDeployment contract.
$HPDCFDeploymentSPList = 'C:\HPIA\IAReport\Deployment\Deployment.splist.txt'
$HPDCFDeploymentRequestFile = 'C:\HPIA\IAReport\Deployment\Deployment.request.json'
$HPDCFDeploymentRetryStateFile = 'C:\HPIA\IAReport\Deployment\Deployment.retry.json'
$HPDCFHPIAExe = 'C:\HPIA\HP Image Assistant\HPImageAssistant.exe'
$HPDCFHPIAReportFolder = 'C:\HPIA\IAReport'
$HPDCFDeploymentHPIAMutexName = 'Global\HPDriverComplianceFramework-HPIA'
$HPDCFDeploymentTimeoutMinutes = 90
$HPDCFMaximumDeploymentAttempts = 3
$HPDCFDeploymentTimeout = [System.TimeSpan]::FromMinutes($HPDCFDeploymentTimeoutMinutes)
$HPDCFDeploymentMutexWaitTimeout = [System.TimeSpan]::FromMinutes($HPDCFDeploymentTimeoutMinutes)

function Set-HPDCFDeploymentCompletedState
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [int]$HPIAExitCode,

        [string]$DeploymentRequestFile = 'C:\HPIA\IAReport\Deployment\Deployment.request.json',

        [string]$SnapshotFolder = 'C:\HPIA\IAReport\Snapshots'
    )

    if (-not (Test-Path -LiteralPath $DeploymentRequestFile -PathType Leaf))
    {
        return
    }

    $DeploymentRequest =
        Get-Content -LiteralPath $DeploymentRequestFile -Raw -ErrorAction Stop |
        ConvertFrom-Json -ErrorAction Stop

    $SnapshotExecutionId =
        [string]$DeploymentRequest.SnapshotExecutionId

    if ([string]::IsNullOrWhiteSpace($SnapshotExecutionId))
    {
        return
    }

    $SnapshotManifest = Get-ChildItem `
        -LiteralPath $SnapshotFolder `
        -Filter '*.manifest.json' `
        -File `
        -ErrorAction Stop |
        Where-Object {
            try
            {
                $Manifest =
                    Get-Content -LiteralPath $_.FullName -Raw -ErrorAction Stop |
                    ConvertFrom-Json -ErrorAction Stop

                [string]$Manifest.ExecutionId -eq $SnapshotExecutionId
            }
            catch
            {
                $false
            }
        } |
        Select-Object -First 1

    if ($null -eq $SnapshotManifest)
    {
        throw "Unable to resolve source snapshot for deployment execution ID [$SnapshotExecutionId]."
    }

    $DeployedMarker =
        $SnapshotManifest.FullName -replace '\.manifest\.json$', '.deployed'

    $DeployedMarkerContent = @(
        "SnapshotExecutionId=$SnapshotExecutionId"
        "DeployedAt=$((Get-Date).ToString('o'))"
        "HPIAExitCode=$HPIAExitCode"
    )

    $DeployedMarkerTemp = "$DeployedMarker.tmp"

    $DeployedMarkerContent |
        Set-Content `
            -LiteralPath $DeployedMarkerTemp `
            -Encoding UTF8 `
            -ErrorAction Stop

    Move-Item `
        -LiteralPath $DeployedMarkerTemp `
        -Destination $DeployedMarker `
        -Force `
        -ErrorAction Stop

    Write-ADTLogEntry -Message "Deployment completion marker created: [$DeployedMarker]"
}


function Remove-HPDCFDeploymentHandoffState
{
    [CmdletBinding()]
    param
    (
        [string[]]$StateFiles = @(
            'C:\HPIA\IAReport\Deployment\Deployment.active',
            'C:\HPIA\IAReport\Deployment\Deployment.request.json',
            'C:\HPIA\IAReport\Deployment\Deployment.splist.txt'
        ),

        [string]$Reason = 'completed'
    )

    foreach ($StateFile in $StateFiles)
    {
        if (Test-Path -LiteralPath $StateFile -PathType Leaf)
        {
            Write-ADTLogEntry -Message "Removing HP-DCF deployment handoff state after $Reason deployment: [$StateFile]"
            Remove-Item -LiteralPath $StateFile -Force -ErrorAction Stop
        }
    }

    Write-ADTLogEntry -Message "HP-DCF deployment handoff cleanup completed after $Reason deployment."
}


function Reset-HPDCFDeploymentRetryState
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [string]$Reason
    )

    try
    {
        Reset-ADTDeferHistory
        Write-ADTLogEntry -Message 'PSADT defer history reset before a later deployment retry.'
    }
    catch
    {
        Write-ADTLogEntry `
            -Message "Unable to reset PSADT defer history after $Reason`: $($_.Exception.Message)" `
            -Severity 2
    }

    try
    {
        Remove-HPDCFDeploymentHandoffState -Reason $Reason
    }
    catch
    {
        Write-ADTLogEntry `
            -Message "Unable to clear HP-DCF deployment handoff state after $Reason`: $($_.Exception.Message)" `
            -Severity 2
    }
}


function Get-HPDCFDeploymentAttemptState
{
    [CmdletBinding()]
    param()

    if (-not (Test-Path -LiteralPath $HPDCFDeploymentRetryStateFile -PathType Leaf))
    {
        return [PSCustomObject]@{
            Valid = $true
            SnapshotExecutionId = ''
            AttemptCount = 0
            Status = 'None'
        }
    }

    try
    {
        $StoredState = Get-Content -LiteralPath $HPDCFDeploymentRetryStateFile -Raw -ErrorAction Stop |
            ConvertFrom-Json -ErrorAction Stop

        if (
            $null -eq $StoredState.PSObject.Properties['SnapshotExecutionId'] -or
            $null -eq $StoredState.PSObject.Properties['AttemptCount'] -or
            $null -eq $StoredState.PSObject.Properties['Status']
        )
        {
            throw 'Retry state is missing required fields.'
        }

        $StoredExecutionId = [string]$StoredState.SnapshotExecutionId
        $StoredAttemptCount = 0
        $AttemptCountIsValid = [int]::TryParse(
            [string]$StoredState.AttemptCount,
            [ref]$StoredAttemptCount
        )
        $StoredStatus = [string]$StoredState.Status

        if (
            [string]::IsNullOrWhiteSpace($StoredExecutionId) -or
            -not $AttemptCountIsValid -or
            $StoredAttemptCount -lt 1 -or
            $StoredAttemptCount -gt 1000 -or
            $StoredStatus -notin @('InProgress', 'Completed', 'TimedOut')
        )
        {
            throw 'Retry state contains an invalid snapshot ID, attempt count, or status.'
        }

        return [PSCustomObject]@{
            Valid = $true
            SnapshotExecutionId = $StoredExecutionId
            AttemptCount = $StoredAttemptCount
            Status = [string]$StoredState.Status
        }
    }
    catch
    {
        Write-ADTLogEntry `
            -Message "Unable to read valid HP-DCF deployment retry state: $($_.Exception.Message)" `
            -Severity 3

        return [PSCustomObject]@{
            Valid = $false
            SnapshotExecutionId = ''
            AttemptCount = 0
            Status = 'Invalid'
        }
    }
}


function Save-HPDCFDeploymentAttemptState
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [PSCustomObject]$State
    )

    $RetryStateFolder = Split-Path -Path $HPDCFDeploymentRetryStateFile -Parent
    if (-not (Test-Path -LiteralPath $RetryStateFolder -PathType Container))
    {
        New-Item -Path $RetryStateFolder -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $TemporaryRetryStateFile = "$HPDCFDeploymentRetryStateFile.tmp"
    $RetryStateJson = ConvertTo-Json -InputObject $State -Depth 4
    Set-Content `
        -LiteralPath $TemporaryRetryStateFile `
        -Value $RetryStateJson `
        -Encoding UTF8 `
        -ErrorAction Stop

    Move-Item `
        -LiteralPath $TemporaryRetryStateFile `
        -Destination $HPDCFDeploymentRetryStateFile `
        -Force `
        -ErrorAction Stop
}


function Register-HPDCFDeploymentAttempt
{
    [CmdletBinding()]
    param()

    if (-not (Test-Path -LiteralPath $HPDCFDeploymentRequestFile -PathType Leaf))
    {
        throw "Deployment request file is missing: [$HPDCFDeploymentRequestFile]. Refusing to start HPIA without a snapshot identity."
    }

    $DeploymentRequest = Get-Content -LiteralPath $HPDCFDeploymentRequestFile -Raw -ErrorAction Stop |
        ConvertFrom-Json -ErrorAction Stop
    $TargetSnapshotExecutionId = [string]$DeploymentRequest.SnapshotExecutionId
    if ([string]::IsNullOrWhiteSpace($TargetSnapshotExecutionId))
    {
        throw 'Deployment request does not contain a snapshot execution ID. Refusing to start HPIA.'
    }

    $ForceRunOverride = ([string]$DeploymentRequest.Mode -eq 'ForceRun')
    $StoredState = Get-HPDCFDeploymentAttemptState
    $Decision = Get-HPDCFDeploymentRetryDecision `
        -SnapshotExecutionId $TargetSnapshotExecutionId `
        -RetrySnapshotExecutionId $StoredState.SnapshotExecutionId `
        -AttemptCount $StoredState.AttemptCount `
        -RetryStateValid $StoredState.Valid `
        -ForceRun $ForceRunOverride `
        -MaximumAttempts $HPDCFMaximumDeploymentAttempts

    if (-not $Decision.Allowed)
    {
        Write-ADTLogEntry `
            -Message "DriverDeployment was blocked before HPIA launch. Snapshot [$TargetSnapshotExecutionId], decision [$($Decision.Reason)], attempts [$($Decision.AttemptCount)] of [$HPDCFMaximumDeploymentAttempts]." `
            -Severity 3
        throw "Automatic DriverDeployment is blocked for snapshot [$TargetSnapshotExecutionId]: $($Decision.Reason)."
    }

    if (-not $StoredState.Valid -and $ForceRunOverride)
    {
        Write-ADTLogEntry `
            -Message 'ForceRun is replacing an unreadable deployment retry state with a fresh snapshot-specific record.' `
            -Severity 2
    }

    $AttemptState = [PSCustomObject]@{
        SnapshotExecutionId = $TargetSnapshotExecutionId
        AttemptCount = $Decision.NextAttemptNumber
        Status = 'InProgress'
        LastAttemptAt = [datetime]::UtcNow.ToString('o')
        LastExitCode = $null
    }

    Save-HPDCFDeploymentAttemptState -State $AttemptState
    Write-ADTLogEntry `
        -Message "Registered DriverDeployment attempt [$($AttemptState.AttemptCount)] of [$HPDCFMaximumDeploymentAttempts] for snapshot [$TargetSnapshotExecutionId]." `
        -Severity 1

    return $AttemptState
}


function Set-HPDCFDeploymentAttemptResult
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [PSCustomObject]$AttemptState,

        [Parameter(Mandatory)]
        [ValidateSet('Completed', 'TimedOut')]
        [string]$Status,

        [Nullable[int]]$ExitCode
    )

    $StoredState = Get-HPDCFDeploymentAttemptState
    if (
        -not $StoredState.Valid -or
        $StoredState.SnapshotExecutionId -ne $AttemptState.SnapshotExecutionId -or
        $StoredState.AttemptCount -ne $AttemptState.AttemptCount
    )
    {
        Write-ADTLogEntry `
            -Message "Could not update deployment attempt result because the persistent state no longer matches attempt [$($AttemptState.AttemptCount)] for snapshot [$($AttemptState.SnapshotExecutionId)]." `
            -Severity 2
        return
    }

    $UpdatedState = [PSCustomObject]@{
        SnapshotExecutionId = $AttemptState.SnapshotExecutionId
        AttemptCount = $AttemptState.AttemptCount
        Status = $Status
        LastAttemptAt = $AttemptState.LastAttemptAt
        LastUpdatedAt = [datetime]::UtcNow.ToString('o')
        LastExitCode = if ($null -ne $ExitCode) { [int]$ExitCode } else { $null }
    }

    Save-HPDCFDeploymentAttemptState -State $UpdatedState
    Write-ADTLogEntry `
        -Message "Deployment attempt [$($AttemptState.AttemptCount)] for snapshot [$($AttemptState.SnapshotExecutionId)] recorded status [$Status]$(if ($null -ne $ExitCode) { " and HPIA exit code [$ExitCode]" })." `
        -Severity 1
}


function Write-HPDCFDeploymentTimeoutDiagnostics
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [PSCustomObject]$AttemptState,

        [Parameter(Mandatory)]
        [datetime]$HPIAStartedAt
    )

    Write-ADTLogEntry `
        -Message "HPIA timeout diagnostics: snapshot [$($AttemptState.SnapshotExecutionId)], attempt [$($AttemptState.AttemptCount)] of [$HPDCFMaximumDeploymentAttempts]. The current SoftPaq may not be identifiable from available HPIA output." `
        -Severity 2

    try
    {
        if (Test-Path -LiteralPath $HPDCFDeploymentSPList -PathType Leaf)
        {
            $SoftPaqIds = @(
                Get-Content -LiteralPath $HPDCFDeploymentSPList -ErrorAction Stop |
                    Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
            )
            Write-ADTLogEntry -Message "Timed-out deployment SPList contains [$($SoftPaqIds.Count)] SoftPaq ID(s): [$($SoftPaqIds -join ', ')]" -Severity 2
        }
        else
        {
            Write-ADTLogEntry -Message "Timed-out deployment SPList was not found: [$HPDCFDeploymentSPList]" -Severity 2
        }
    }
    catch
    {
        Write-ADTLogEntry -Message "Unable to read the timed-out deployment SPList: $($_.Exception.Message)" -Severity 2
    }

    try
    {
        $RecentHPIALogs = @(
            Get-ChildItem `
                -LiteralPath $HPDCFDeploymentReportFolder `
                -Filter '*.log' `
                -File `
                -Recurse `
                -ErrorAction Stop |
                Where-Object {
                    $_.Name -match '(?i)HPIA|Image.?Assistant' -and
                    $_.LastWriteTimeUtc -ge $HPIAStartedAt.ToUniversalTime().AddMinutes(-2)
                } |
                Sort-Object -Property LastWriteTimeUtc -Descending |
                Select-Object -First 1
        )

        if ($RecentHPIALogs.Count -eq 0)
        {
            Write-ADTLogEntry -Message "No recent HPIA debug log was found under [$HPDCFDeploymentReportFolder]." -Severity 2
            return
        }

        $RecentHPIALog = $RecentHPIALogs[0]
        $RecentHPIALogLines = @(Get-Content -LiteralPath $RecentHPIALog.FullName -Tail 40 -ErrorAction Stop)
        $PotentialSoftPaqIdMatches = @(
            foreach ($HPIALogLine in $RecentHPIALogLines)
            {
                if ($HPIALogLine -match '(?i)\b(?:sp|softpaq)\s*[-:#]?\s*(?:sp)?(\d{5,8})\b')
                {
                    $Matches[1]
                }
            }
        )
        $PotentialSoftPaqIds = @($PotentialSoftPaqIdMatches | Sort-Object -Unique)

        if ($PotentialSoftPaqIds.Count -gt 0)
        {
            Write-ADTLogEntry -Message "Potential SoftPaq IDs mentioned in the recent HPIA log (best effort): [$($PotentialSoftPaqIds -join ', ')]" -Severity 2
        }

        Write-ADTLogEntry -Message "Last 40 lines from recent HPIA log [$($RecentHPIALog.FullName)]:" -Severity 2
        foreach ($HPIALogLine in $RecentHPIALogLines)
        {
            Write-ADTLogEntry -Message "HPIA: $HPIALogLine" -Severity 2
        }
    }
    catch
    {
        Write-ADTLogEntry -Message "Unable to read a recent HPIA debug log: $($_.Exception.Message)" -Severity 2
    }
}


function Install-ADTDeployment
{
    [CmdletBinding()]
    param
    (
    )

    ##================================================
    ## MARK: Pre-Install
    ##================================================
    $adtSession.InstallPhase = "Pre-$($adtSession.DeploymentType)"

    ## Show Welcome Message, close processes if specified, allow up to 3 deferrals, verify there is enough disk space to complete the install, and persist the prompt.
    $saiwParams = @{
        AllowDefer = $true
        DeferTimes = 3
        CheckDiskSpace = $true
        PersistPrompt = $true
    }
    if ($adtSession.AppProcessesToClose.Count -gt 0)
    {
        $saiwParams.Add('CloseProcesses', $adtSession.AppProcessesToClose)
    }
    Show-ADTInstallationWelcome @saiwParams

    ## Show Progress Message (with the default message).
    Show-ADTInstallationProgress

    ## <Perform Pre-Installation tasks here>


    ##================================================
    ## MARK: Install
    ##================================================
    $adtSession.InstallPhase = $adtSession.DeploymentType

    ## Handle Zero-Config MSI installations.
    if ($adtSession.UseDefaultMsi)
    {
        $ExecuteDefaultMSISplat = @{ Action = $adtSession.DeploymentType; FilePath = $adtSession.DefaultMsiFile }
        if ($adtSession.DefaultMstFile)
        {
            $ExecuteDefaultMSISplat.Add('Transforms', $adtSession.DefaultMstFile)
        }
        Start-ADTMsiProcess @ExecuteDefaultMSISplat
        if ($adtSession.DefaultMspFiles)
        {
            $adtSession.DefaultMspFiles | Start-ADTMsiProcess -Action Patch
        }
    }

    ## Execute the frozen HP-DCF deployment payload.
    $HPIAArguments = @(
        '/Operation:Analyze'
        '/Action:Install'
        "/SPList:`"$HPDCFDeploymentSPList`""
        '/AutoCleanup'
        '/Noninteractive'
        '/Debug'
        "/ReportFolder:`"$HPDCFHPIAReportFolder`""
    ) -join ' '

    # The asynchronous PSADT path returns before native exit-code handling.
    # DriverDeployment classifies the completed task result after its bounded wait.
    $HPIAHandledExitCodes = @(0, 256, 3020, 4098, 4099)
    $HPIARebootExitCodes = @($adtSession.AppRebootExitCodes)

    Write-ADTLogEntry -Message "Starting HP Image Assistant deployment from SPList: [$HPDCFDeploymentSPList]"
    Write-ADTLogEntry -Message "HP Image Assistant arguments: [$HPIAArguments]"
    Write-ADTLogEntry -Message "HPIA handled exit codes: [$($HPIAHandledExitCodes -join ', ')]"
    Write-ADTLogEntry -Message "HPIA reboot exit codes: [$($HPIARebootExitCodes -join ', ')]"

    $HPDCFDeploymentHPIALifecycleModule = 'C:\HPIA\Automation\HPIALifecycle.psm1'
    $HPDCFDeploymentStateManagementModule = 'C:\HPIA\Automation\HPDCFStateManagement.psm1'
    Import-Module -Name $HPDCFDeploymentHPIALifecycleModule -ErrorAction Stop
    Import-Module -Name $HPDCFDeploymentStateManagementModule -ErrorAction Stop

    if (
        -not (Get-Command -Name 'Stop-HPDCFProcessTree' -ErrorAction SilentlyContinue) -or
        -not (Get-Command -Name 'Get-HPDCFProcessStartTime' -ErrorAction SilentlyContinue) -or
        -not (Get-Command -Name 'Get-HPDCFDeploymentRetryDecision' -ErrorAction SilentlyContinue)
    )
    {
        throw 'The installed HP-DCF shared modules do not support safe process-tree timeout handling and deployment retry limits. Update the HP-DCF framework before starting DriverDeployment.'
    }

    # Acquire after the user prompt so a deferred session does not hold HPIA execution ownership.
    $HPDCFDeploymentHPIAMutex = $null
    $HPDCFDeploymentHPIAMutexAcquired = $false

    try
    {
        try
        {
            $HPDCFDeploymentHPIAMutex = New-Object System.Threading.Mutex(
                $false,
                $HPDCFDeploymentHPIAMutexName
            )
            $HPDCFDeploymentHPIAMutexAcquired =
                $HPDCFDeploymentHPIAMutex.WaitOne($HPDCFDeploymentMutexWaitTimeout)
        }
        catch [System.Threading.AbandonedMutexException]
        {
            $HPDCFDeploymentHPIAMutexAcquired = $true
            Write-ADTLogEntry `
                -Message 'The shared HPIA execution mutex was abandoned by a previous process; DriverDeployment acquired it for recovery.' `
                -Severity 2
        }
        catch
        {
            Write-ADTLogEntry `
                -Message "Unable to acquire the shared HPIA execution mutex: $($_.Exception.Message). Clearing deployment state for a later retry." `
                -Severity 3
            Reset-HPDCFDeploymentRetryState -Reason 'HPIA-mutex-error'
            throw
        }

        if (-not $HPDCFDeploymentHPIAMutexAcquired)
        {
            Write-ADTLogEntry `
                -Message "Unable to acquire the shared HPIA execution mutex within [$HPDCFDeploymentTimeoutMinutes] minutes. Clearing deployment state for a later retry." `
                -Severity 2
            Reset-HPDCFDeploymentRetryState -Reason 'HPIA-mutex-timeout'
            throw "The shared HPIA execution mutex was unavailable for [$HPDCFDeploymentTimeoutMinutes] minutes."
        }

        Write-ADTLogEntry -Message 'Acquired the shared HPIA execution mutex for DriverDeployment.'

        try
        {
            $DeploymentAttemptState = Register-HPDCFDeploymentAttempt
            $HPIAStartedAt = Get-Date
            $HPIAExecution = Start-ADTProcess `
                -FilePath $HPDCFHPIAExe `
                -ArgumentList $HPIAArguments `
                -WaitForChildProcesses `
                -NoWait `
                -PassThru

            if ($HPIAExecution.Process -isnot [System.Diagnostics.Process])
            {
                throw 'PSADT did not return the HPIA process handle required for process-tree timeout handling.'
            }

            $HPIAProcessStartTime = Get-HPDCFProcessStartTime `
                -Process $HPIAExecution.Process `
                -LogAction {
                    param($Message, $Level)
                    $Severity = switch ($Level)
                    {
                        'ERROR'   { 3 }
                        'WARNING' { 2 }
                        default   { 0 }
                    }
                    Write-ADTLogEntry -Message $Message -Severity $Severity
                }

            if (-not $HPIAExecution.Task.Wait($HPDCFDeploymentTimeout))
            {
                Write-ADTLogEntry `
                    -Message "HP Image Assistant deployment exceeded the [$HPDCFDeploymentTimeoutMinutes]-minute timeout. Terminating the HPIA process tree before retry-state cleanup." `
                    -Severity 3

                Write-HPDCFDeploymentTimeoutDiagnostics `
                    -AttemptState $DeploymentAttemptState `
                    -HPIAStartedAt $HPIAStartedAt

                $StopProcessTreeParameters = @{
                    Process = $HPIAExecution.Process
                    LogAction = {
                        param($Message, $Level)
                        $Severity = switch ($Level)
                        {
                            'ERROR'   { 3 }
                            'WARNING' { 2 }
                            default   { 0 }
                        }
                        Write-ADTLogEntry -Message $Message -Severity $Severity
                    }
                }
                if ($null -ne $HPIAProcessStartTime)
                {
                    $StopProcessTreeParameters.ProcessStartTime = $HPIAProcessStartTime
                }
                Stop-HPDCFProcessTree @StopProcessTreeParameters

                try
                {
                    $null = $HPIAExecution.Task.GetAwaiter().GetResult()
                }
                catch
                {
                    Write-ADTLogEntry `
                        -Message "The PSADT HPIA task completed with an error after its process tree was stopped: $($_.Exception.Message)" `
                        -Severity 2
                }

                try
                {
                    Set-HPDCFDeploymentAttemptResult `
                        -AttemptState $DeploymentAttemptState `
                        -Status 'TimedOut' `
                        -ExitCode $null
                }
                catch
                {
                    Write-ADTLogEntry `
                        -Message "Unable to record the timed-out deployment attempt result: $($_.Exception.Message)" `
                        -Severity 2
                }

                throw [System.TimeoutException]::new(
                    "HP Image Assistant deployment exceeded the [$HPDCFDeploymentTimeoutMinutes]-minute timeout."
                )
            }

            $HPIAResult = $HPIAExecution.Task.GetAwaiter().GetResult()
            try
            {
                Set-HPDCFDeploymentAttemptResult `
                    -AttemptState $DeploymentAttemptState `
                    -Status 'Completed' `
                    -ExitCode ([int]$HPIAResult.ExitCode)
            }
            catch
            {
                Write-ADTLogEntry `
                    -Message "Unable to record the completed deployment attempt result: $($_.Exception.Message)" `
                    -Severity 2
            }
        }
        catch
        {
            $HPIAProcessError = $_
            $HPIAProcessTimedOut = (
                $HPIAProcessError.Exception -is [System.TimeoutException] -or
                $HPIAProcessError.Exception -is [System.OperationCanceledException] -or
                $HPIAProcessError.FullyQualifiedErrorId -match 'ProcessExecutionTimedOut|ProcessExecutionCancelled'
            )

            if ($HPIAProcessTimedOut)
            {
                Write-ADTLogEntry `
                    -Message 'The HPIA process tree was stopped. Resetting PSADT defer history and deployment handoff state for a later retry.' `
                    -Severity 2
                Reset-HPDCFDeploymentRetryState -Reason 'HPIA-timeout'
            }

            throw
        }
    }
    finally
    {
        if ($HPDCFDeploymentHPIAMutexAcquired)
        {
            try
            {
                $null = $HPDCFDeploymentHPIAMutex.ReleaseMutex()
                Write-ADTLogEntry -Message 'Released the shared HPIA execution mutex after DriverDeployment.'
            }
            catch
            {
                Write-ADTLogEntry `
                    -Message "Unable to release the shared HPIA execution mutex: $($_.Exception.Message)" `
                    -Severity 2
            }
        }

        if ($null -ne $HPDCFDeploymentHPIAMutex)
        {
            $HPDCFDeploymentHPIAMutex.Dispose()
        }
    }

    $HPIAExitCode = [int]$HPIAResult.ExitCode
    Write-ADTLogEntry -Message "HP Image Assistant finished with exit code [$HPIAExitCode]."

    switch ($HPIAExitCode)
    {
        0
        {
            Write-ADTLogEntry -Message 'HP Image Assistant deployment completed successfully.'
        }

        256
        {
            Write-ADTLogEntry -Message 'HP Image Assistant completed with no applicable recommendations.'
        }

        1641
        {
            Write-ADTLogEntry -Message 'HP Image Assistant completed successfully and initiated a restart.'
        }

        3010
        {
            Write-ADTLogEntry -Message 'HP Image Assistant completed successfully and requires a restart.'
        }

        3020
        {
            Write-ADTLogEntry `
                -Message 'HP Image Assistant deployment failed: one or more SoftPaq installations failed. Exit code [3020].' `
                -Severity 3

            Remove-HPDCFDeploymentHandoffState -Reason 'failed'

            $script:FinalExitCode = $HPIAExitCode
            return
        }

        4098
        {
            Write-ADTLogEntry `
                -Message 'HP Image Assistant deployment failed: no internet connection. Exit code [4098].' `
                -Severity 3

            Remove-HPDCFDeploymentHandoffState -Reason 'failed'

            $script:FinalExitCode = $HPIAExitCode
            return
        }

        4099
        {
            Write-ADTLogEntry `
                -Message 'HP Image Assistant deployment failed: invalid SoftPaq number in SPList. Exit code [4099].' `
                -Severity 3

            Remove-HPDCFDeploymentHandoffState -Reason 'failed'

            $script:FinalExitCode = $HPIAExitCode
            return
        }

        default
        {
            Write-ADTLogEntry `
                -Message "HP Image Assistant deployment failed with exit code [$HPIAExitCode]." `
                -Severity 3

            Remove-HPDCFDeploymentHandoffState -Reason 'failed'

            $script:FinalExitCode = $HPIAExitCode
            return
        }
    }



    ##================================================
    ## MARK: Post-Install
    ##================================================
    $adtSession.InstallPhase = "Post-$($adtSession.DeploymentType)"

    ## <Perform Post-Installation tasks here>

    ## HPIA reached a successful or reboot-required final state.
    ## Persist successful deployment completion for the source snapshot before
    ## removing the transient deployment handoff state.
    Set-HPDCFDeploymentCompletedState -HPIAExitCode $HPIAExitCode

    ## Remove the completed HP-DCF deployment handoff state.
    Remove-HPDCFDeploymentHandoffState -Reason 'successful'

    Write-ADTLogEntry -Message 'HP-DCF deployment handoff completed successfully.'

    if ($HPIAExitCode -in $HPIARebootExitCodes)
    {
        Write-ADTLogEntry -Message "Preserving HPIA reboot exit code [$HPIAExitCode] for PSADT session completion."
        $script:FinalExitCode = $HPIAExitCode
    }



    ## Display the appropriate completion prompt.
    if ($HPIAExitCode -in $HPIARebootExitCodes)
    {
        Write-ADTLogEntry -Message "Displaying restart prompt for HPIA exit code [$HPIAExitCode]."
        Show-ADTInstallationRestartPrompt `
            -CountdownSeconds 300 `
            -CountdownNoHideSeconds 300
    }
    elseif (!$adtSession.UseDefaultMsi)
    {
        Show-ADTInstallationPrompt `
            -Message (Get-ADTStringTable).BalloonTip.Complete.Install `
            -ButtonRightText 'OK'
    }
}

function Uninstall-ADTDeployment
{
    [CmdletBinding()]
    param
    (
    )

    ##================================================
    ## MARK: Pre-Uninstall
    ##================================================
    $adtSession.InstallPhase = "Pre-$($adtSession.DeploymentType)"

    ## If there are processes to close, show Welcome Message with a 60 second countdown before automatically closing.
    if ($adtSession.AppProcessesToClose.Count -gt 0)
    {
        Show-ADTInstallationWelcome -CloseProcesses $adtSession.AppProcessesToClose -CloseProcessesCountdown 60
    }

    ## Show Progress Message (with the default message).
    Show-ADTInstallationProgress

    ## <Perform Pre-Uninstallation tasks here>


    ##================================================
    ## MARK: Uninstall
    ##================================================
    $adtSession.InstallPhase = $adtSession.DeploymentType

    ## Handle Zero-Config MSI uninstallations.
    if ($adtSession.UseDefaultMsi)
    {
        $ExecuteDefaultMSISplat = @{ Action = $adtSession.DeploymentType; FilePath = $adtSession.DefaultMsiFile }
        if ($adtSession.DefaultMstFile)
        {
            $ExecuteDefaultMSISplat.Add('Transforms', $adtSession.DefaultMstFile)
        }
        Start-ADTMsiProcess @ExecuteDefaultMSISplat
    }

    ## <Perform Uninstallation tasks here>


    ##================================================
    ## MARK: Post-Uninstallation
    ##================================================
    $adtSession.InstallPhase = "Post-$($adtSession.DeploymentType)"

    ## <Perform Post-Uninstallation tasks here>
}

function Repair-ADTDeployment
{
    [CmdletBinding()]
    param
    (
    )

    ##================================================
    ## MARK: Pre-Repair
    ##================================================
    $adtSession.InstallPhase = "Pre-$($adtSession.DeploymentType)"

    ## If there are processes to close, show Welcome Message with a 60 second countdown before automatically closing.
    if ($adtSession.AppProcessesToClose.Count -gt 0)
    {
        Show-ADTInstallationWelcome -CloseProcesses $adtSession.AppProcessesToClose -CloseProcessesCountdown 60
    }

    ## Show Progress Message (with the default message).
    Show-ADTInstallationProgress

    ## <Perform Pre-Repair tasks here>


    ##================================================
    ## MARK: Repair
    ##================================================
    $adtSession.InstallPhase = $adtSession.DeploymentType

    ## Handle Zero-Config MSI repairs.
    if ($adtSession.UseDefaultMsi)
    {
        $ExecuteDefaultMSISplat = @{ Action = $adtSession.DeploymentType; FilePath = $adtSession.DefaultMsiFile }
        if ($adtSession.DefaultMstFile)
        {
            $ExecuteDefaultMSISplat.Add('Transforms', $adtSession.DefaultMstFile)
        }
        Start-ADTMsiProcess @ExecuteDefaultMSISplat
    }

    ## <Perform Repair tasks here>


    ##================================================
    ## MARK: Post-Repair
    ##================================================
    $adtSession.InstallPhase = "Post-$($adtSession.DeploymentType)"

    ## <Perform Post-Repair tasks here>
}


##================================================
## MARK: Initialization
##================================================

# Set strict error handling across entire operation.
$ErrorActionPreference = [System.Management.Automation.ActionPreference]::Stop
$ProgressPreference = [System.Management.Automation.ActionPreference]::SilentlyContinue
Set-StrictMode -Version 1

# Import the module and instantiate a new session.
try
{
    # Import the module locally if available, otherwise try to find it from PSModulePath.
    if (Test-Path -LiteralPath "$PSScriptRoot\PSAppDeployToolkit\PSAppDeployToolkit.psd1" -PathType Leaf)
    {
        Get-ChildItem -LiteralPath "$PSScriptRoot\PSAppDeployToolkit" -Recurse -File | Unblock-File -ErrorAction Ignore
        Import-Module -FullyQualifiedName @{ ModuleName = "$PSScriptRoot\PSAppDeployToolkit\PSAppDeployToolkit.psd1"; Guid = '8c3c366b-8606-4576-9f2d-4051144f7ca2'; ModuleVersion = '4.1.8' } -Force
    }
    else
    {
        Import-Module -FullyQualifiedName @{ ModuleName = 'PSAppDeployToolkit'; Guid = '8c3c366b-8606-4576-9f2d-4051144f7ca2'; ModuleVersion = '4.1.8' } -Force
    }

    # Open a new deployment session, replacing $adtSession with a DeploymentSession.
    $iadtParams = Get-ADTBoundParametersAndDefaultValues -Invocation $MyInvocation
    $adtSession = Remove-ADTHashtableNullOrEmptyValues -Hashtable $adtSession
    $adtSession = Open-ADTSession @adtSession @iadtParams -PassThru
}
catch
{
    $Host.UI.WriteErrorLine((Out-String -InputObject $_ -Width ([System.Int32]::MaxValue)))
    exit 60008
}


##================================================
## MARK: Invocation
##================================================

# Commence the actual deployment operation.
try
{
    # Import any found extensions before proceeding with the deployment.
    Get-ChildItem -LiteralPath $PSScriptRoot -Directory | & {
        process
        {
            if ($_.Name -match 'PSAppDeployToolkit\..+$')
            {
                Get-ChildItem -LiteralPath $_.FullName -Recurse -File | Unblock-File -ErrorAction Ignore
                Import-Module -Name $_.FullName -Force
            }
        }
    }

    # Invoke the deployment and close out the session.
    & "$($adtSession.DeploymentType)-ADTDeployment"

    if ($null -ne $script:FinalExitCode)
    {
        Close-ADTSession -ExitCode $script:FinalExitCode
    }
    else
    {
        Close-ADTSession
    }
}
catch
{
    # An unhandled error has been caught.
    $mainErrorMessage = "An unhandled error within [$($MyInvocation.MyCommand.Name)] has occurred.`n$(Resolve-ADTErrorRecord -ErrorRecord $_)"
    Write-ADTLogEntry -Message $mainErrorMessage -Severity 3

    ## Error details hidden from the user by default. Show a simple dialog with full stack trace:
    # Show-ADTDialogBox -Text $mainErrorMessage -Icon Stop -NoWait

    ## Or, a themed dialog with basic error message:
    # Show-ADTInstallationPrompt -Message "$($adtSession.DeploymentType) failed at line $($_.InvocationInfo.ScriptLineNumber), char $($_.InvocationInfo.OffsetInLine):`n$($_.InvocationInfo.Line.Trim())`n`nMessage:`n$($_.Exception.Message)" -ButtonRightText OK -Icon Error -NoWait

    Close-ADTSession -ExitCode 60001
}

