<#
.SYNOPSIS
    HP Driver Compliance Framework - Shared HPIA Lifecycle Module

.DESCRIPTION
    Provides transactional HP Image Assistant installation and update management
    for DriverEvaluator and DriverDeployer ForceAll processing, plus shared
    discovery and selection of newly generated HPIA JSON reports.

    The module validates downloaded and staged HPIA payloads before promotion,
    recovers interrupted updates, and restores the previous installation when
    promotion or post-promotion validation fails. Callers supply their existing
    logging action so component logs remain independent.

.FUNCTIONS
    Invoke-HPDCFHPIAInstallOrUpdate
        Checks the current HPIA release and installs or updates it transactionally.

    Invoke-HPDCFProcessWithTimeout
        Starts a process, waits for a bounded duration, and terminates its process tree on timeout.

    Stop-HPDCFProcessTree
        Terminates a process and its descendants and waits until the tracked tree has exited.

    Get-HPDCFHPIAJsonReportState
        Captures the timestamp and size of JSON reports in an HPIA report folder.

    Find-HPDCFLatestHPIAReport
        Selects the newest valid new or modified HPIA JSON report.

    Get-HPDCFProcessStartTime
        Reads a process start time without allowing an exit race to throw unhandled.

    Get-HPIABaseVersion
        Internal helper that extracts the three-part HPIA release version.

.INPUTS
    Function parameters are supplied directly by the calling automation script.

.OUTPUTS
    HPIA lifecycle and process helpers write no success output to the pipeline.
    Report-state and report-selection helpers return the captured state or
    selected report object.

.NOTES
    HPIA files are managed under C:\HPIA.
#>
function Write-HPDCFProcessLog
{
    [CmdletBinding()]
    param
    (
        [scriptblock]$LogAction,

        [Parameter(Mandatory)]
        [string]$Message,

        [ValidateSet('INFO', 'WARNING', 'ERROR')]
        [string]$Level = 'INFO'
    )

    if ($null -ne $LogAction)
    {
        try
        {
            & $LogAction -Message $Message -Level $Level
        }
        catch
        {
        }
    }
}


function Get-HPDCFHPIAJsonReportState
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [string]$ReportFolder
    )

    $State = @{}

    Get-ChildItem `
        -LiteralPath $ReportFolder `
        -Filter '*.json' `
        -File `
        -ErrorAction SilentlyContinue |
        ForEach-Object {
            $State[$_.FullName] = @{
                LastWriteTimeUtc = $_.LastWriteTimeUtc
                Length           = $_.Length
            }
        }

    return $State
}


function Find-HPDCFLatestHPIAReport
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [string]$ReportFolder,

        [AllowNull()]
        [hashtable]$ReportsBefore = @{},

        [scriptblock]$LogAction
    )

    if ($null -eq $ReportsBefore)
    {
        $ReportsBefore = @{}
    }

    $ChangedReports = @()

    foreach ($Report in @(
        Get-ChildItem `
            -LiteralPath $ReportFolder `
            -Filter '*.json' `
            -File `
            -ErrorAction SilentlyContinue
    ))
    {
        $IsChanged = $false

        if (-not $ReportsBefore.ContainsKey($Report.FullName))
        {
            $IsChanged = $true
        }
        else
        {
            $Previous = $ReportsBefore[$Report.FullName]

            if (
                $Report.LastWriteTimeUtc -ne $Previous.LastWriteTimeUtc -or
                $Report.Length -ne $Previous.Length
            )
            {
                $IsChanged = $true
            }
        }

        if (-not $IsChanged)
        {
            continue
        }

        try
        {
            $Content = Get-Content `
                -LiteralPath $Report.FullName `
                -Raw `
                -ErrorAction Stop |
                ConvertFrom-Json -ErrorAction Stop

            if ($null -eq $Content.HPIA)
            {
                continue
            }

            $LastAnalyzedDateString =
                [string]$Content.HPIA.LastAnalyzedDate

            if ([string]::IsNullOrWhiteSpace($LastAnalyzedDateString))
            {
                continue
            }

            $AnalyzedAt = [DateTimeOffset]::Parse(
                $LastAnalyzedDateString,
                [System.Globalization.CultureInfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::RoundtripKind
            )

            $ChangedReports += [PSCustomObject]@{
                File       = $Report
                Content    = $Content
                AnalyzedAt = $AnalyzedAt
            }
        }
        catch
        {
            Write-HPDCFProcessLog `
                -LogAction $LogAction `
                -Message "Unable to parse changed HPIA JSON report [$($Report.FullName)]: $($_.Exception.Message)" `
                -Level 'WARNING'
        }
    }

    if ($ChangedReports.Count -eq 0)
    {
        return $null
    }

    return $ChangedReports |
        Sort-Object -Property AnalyzedAt -Descending |
        Select-Object -First 1
}


function Get-HPDCFProcessStartTime
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [System.Diagnostics.Process]$Process,

        [scriptblock]$LogAction
    )

    try
    {
        $Process.Refresh()
        return $Process.StartTime.ToUniversalTime()
    }
    catch
    {
        Write-HPDCFProcessLog `
            -LogAction $LogAction `
            -Level 'WARNING' `
            -Message "Unable to read start time from process handle [$($Process.Id)]; checking the live process record: $($_.Exception.Message)"
    }

    try
    {
        if ($Process.HasExited)
        {
            return $null
        }

        $TargetProcessId = $Process.Id
        $ProcessRecord = Get-CimInstance `
            -ClassName Win32_Process `
            -Filter "ProcessId = $TargetProcessId" `
            -ErrorAction Stop

        if ($null -ne $ProcessRecord -and $null -ne $ProcessRecord.CreationDate)
        {
            return $ProcessRecord.CreationDate.ToUniversalTime()
        }
    }
    catch
    {
        Write-HPDCFProcessLog `
            -LogAction $LogAction `
            -Level 'WARNING' `
            -Message "Unable to resolve a live creation time for process [$($Process.Id)]: $($_.Exception.Message)"
    }

    return $null
}


function Invoke-HPDCFTaskKillTree
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [string]$TaskKillPath,

        [Parameter(Mandatory)]
        [int]$TargetProcessId
    )

    $TaskKillProcess = Start-Process `
        -FilePath $TaskKillPath `
        -ArgumentList "/PID $TargetProcessId /T /F" `
        -PassThru `
        -WindowStyle Hidden `
        -Wait `
        -ErrorAction Stop

    try
    {
        return [int]$TaskKillProcess.ExitCode
    }
    finally
    {
        $TaskKillProcess.Dispose()
    }
}


function Stop-HPDCFProcessTree
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [System.Diagnostics.Process]$Process,

        [datetime]$ProcessStartTime,

        [scriptblock]$LogAction
    )

    $TargetProcessId = $Process.Id
    $TargetProcessKey = [string]$TargetProcessId
    try
    {
        $TargetProcessName = $Process.ProcessName
    }
    catch
    {
        $TargetProcessName = 'unknown'
    }

    if (
        -not $PSBoundParameters.ContainsKey('ProcessStartTime') -or
        [datetime]::MinValue -eq $ProcessStartTime
    )
    {
        $ProcessStartTime = Get-HPDCFProcessStartTime -Process $Process -LogAction $LogAction
    }

    $ProcessIdentityAttempt = 0
    $ProcessIdentityPollIntervalSeconds = 30
    while ($null -eq $ProcessStartTime -or [datetime]::MinValue -eq $ProcessStartTime)
    {
        $ProcessIdentityAttempt++
        if (($ProcessIdentityAttempt -eq 1) -or (($ProcessIdentityAttempt % 30) -eq 0))
        {
            Write-HPDCFProcessLog `
                -LogAction $LogAction `
                -Level 'ERROR' `
                -Message "Unable to establish a safe creation-time identity for timed-out process [$TargetProcessId] on check [$ProcessIdentityAttempt]. Keeping HPIA ownership and retrying rather than terminating a PID that could have been reused."
        }

        $IdentityRetryDelay = if ($ProcessIdentityAttempt -ge 5) { $ProcessIdentityPollIntervalSeconds } else { 1 }
        Start-Sleep -Seconds $IdentityRetryDelay
        $ProcessStartTime = Get-HPDCFProcessStartTime -Process $Process -LogAction $LogAction
    }

    $TargetProcessStartTime = $ProcessStartTime.ToUniversalTime()
    $TaskKillPath = Join-Path -Path $env:SystemRoot -ChildPath 'System32\taskkill.exe'

    $TaskKillAvailable = Test-Path -LiteralPath $TaskKillPath -PathType Leaf
    if (-not $TaskKillAvailable)
    {
        Write-HPDCFProcessLog `
            -LogAction $LogAction `
            -Level 'ERROR' `
            -Message "Windows process-tree termination utility was not found: [$TaskKillPath]. Keeping HPIA ownership while monitoring the tracked process tree."
    }

    Write-HPDCFProcessLog `
        -LogAction $LogAction `
        -Message "Terminating timed-out process tree rooted at [$TargetProcessName, PID $TargetProcessId]."

    $TerminationAttempt = 0
    $TaskKillAttemptCount = 0
    $LastTaskKillAttemptAt = [datetime]::MinValue
    $MaximumInitialTerminationAttempts = 5
    $TaskKillRetryInterval = [timespan]::FromMinutes(5)
    $PassiveSnapshotIntervalSeconds = 30
    $TrackedProcesses = @{}
    $TrackedProcesses[$TargetProcessKey] = [pscustomobject]@{
        ProcessId    = $TargetProcessId
        CreationDate = $TargetProcessStartTime
        IsRoot       = $true
    }
    $SnapshotFailureCount = 0

    while ($true)
    {
        $TerminationAttempt++
        try
        {
            $CurrentProcessSnapshot = @(
                Get-CimInstance `
                    -ClassName Win32_Process `
                    -ErrorAction Stop
            )
            $SnapshotFailureCount = 0
        }
        catch
        {
            $SnapshotFailureCount++

            if (($SnapshotFailureCount -eq 1) -or (($SnapshotFailureCount % 30) -eq 0))
            {
                Write-HPDCFProcessLog `
                    -LogAction $LogAction `
                    -Level 'WARNING' `
                    -Message "Unable to inspect the timed-out HPIA process tree on attempt [$TerminationAttempt]: $($_.Exception.Message). Keeping HPIA ownership and retrying."
            }

            $SnapshotRetryDelay = if ($TerminationAttempt -ge $MaximumInitialTerminationAttempts) {
                $PassiveSnapshotIntervalSeconds
            }
            else {
                1
            }
            Start-Sleep -Seconds $SnapshotRetryDelay
            continue
        }

        $RootProcessRecord = $CurrentProcessSnapshot |
            Where-Object { [int]$_.ProcessId -eq $TargetProcessId } |
            Select-Object -First 1

        try
        {
            $Process.Refresh()
            $RootProcessHasExited = $Process.HasExited
        }
        catch
        {
            $RootProcessHasExited = $true
            if (
                $null -ne $RootProcessRecord -and
                $RootProcessRecord.CreationDate.ToUniversalTime() -eq $TargetProcessStartTime
            )
            {
                $RootProcessHasExited = $false
            }

            Write-HPDCFProcessLog `
                -LogAction $LogAction `
                -Level 'WARNING' `
                -Message "Unable to refresh timed-out process handle [$TargetProcessId]; checking the captured process identity in the live process snapshot: $($_.Exception.Message)"
        }

        if (-not $RootProcessHasExited -and $null -ne $RootProcessRecord)
        {
            $TrackedProcesses[$TargetProcessKey].CreationDate =
                $RootProcessRecord.CreationDate.ToUniversalTime()
        }

        $KnownProcessIds = @(
            $TrackedProcesses.Keys |
                ForEach-Object { [int]$_ }
        )

        do
        {
            $NewChildren = @(
                $CurrentProcessSnapshot |
                    Where-Object {
                        ([int]$_.ParentProcessId) -in $KnownProcessIds -and
                        ([int]$_.ProcessId) -notin $KnownProcessIds
                    }
            )

            foreach ($ChildProcess in $NewChildren)
            {
                $ParentProcessId = [int]$ChildProcess.ParentProcessId
                $ParentIdentity = $TrackedProcesses[[string]$ParentProcessId]
                $ParentRecord = $CurrentProcessSnapshot |
                    Where-Object { [int]$_.ProcessId -eq $ParentProcessId } |
                    Select-Object -First 1
                $ChildCreationDate = $ChildProcess.CreationDate.ToUniversalTime()

                if ($ChildCreationDate -lt $ParentIdentity.CreationDate)
                {
                    continue
                }

                if (
                    $null -ne $ParentRecord -and
                    $ParentRecord.CreationDate.ToUniversalTime() -ne $ParentIdentity.CreationDate -and
                    $ChildCreationDate -ge $ParentRecord.CreationDate.ToUniversalTime()
                )
                {
                    continue
                }

                $ChildProcessId = [int]$ChildProcess.ProcessId
                $TrackedProcesses[[string]$ChildProcessId] = [pscustomobject]@{
                    ProcessId    = $ChildProcessId
                    CreationDate = $ChildCreationDate
                    IsRoot       = $false
                }
                $KnownProcessIds += $ChildProcessId
            }
        }
        while ($NewChildren.Count -gt 0)

        try
        {
            $Process.Refresh()
            $RootProcessHasExited = $Process.HasExited
        }
        catch
        {
            $RootProcessHasExited = $true
            if (
                $null -ne $RootProcessRecord -and
                $RootProcessRecord.CreationDate.ToUniversalTime() -eq $TrackedProcesses[$TargetProcessKey].CreationDate
            )
            {
                $RootProcessHasExited = $false
            }
        }

        $Now = [datetime]::UtcNow
        $ShouldAttemptTaskKill = (
            $TaskKillAttemptCount -lt $MaximumInitialTerminationAttempts -or
            ($Now - $LastTaskKillAttemptAt) -ge $TaskKillRetryInterval
        )

        if (-not $RootProcessHasExited -and $TaskKillAvailable -and $ShouldAttemptTaskKill)
        {
            $TaskKillAttemptCount++
            $LastTaskKillAttemptAt = $Now
            try
            {
                $RootKillExitCode = Invoke-HPDCFTaskKillTree `
                    -TaskKillPath $TaskKillPath `
                    -TargetProcessId $TargetProcessId

                if ($RootKillExitCode -ne 0)
                {
                    if (($TaskKillAttemptCount -eq 1) -or (($TaskKillAttemptCount % 5) -eq 0))
                    {
                        Write-HPDCFProcessLog `
                            -LogAction $LogAction `
                            -Level 'WARNING' `
                            -Message "taskkill returned exit code [$RootKillExitCode] for HPIA process [$TargetProcessId] on termination attempt [$TaskKillAttemptCount]; verifying process-tree exit."
                    }
                }
            }
            catch
            {
                Write-HPDCFProcessLog `
                    -LogAction $LogAction `
                    -Level 'WARNING' `
                    -Message "Unable to terminate HPIA process tree [$TargetProcessId] on termination attempt [$TaskKillAttemptCount]: $($_.Exception.Message)"
            }
        }

        $RemainingTrackedProcesses = @(
            foreach ($TrackedProcess in $TrackedProcesses.Values)
            {
                $CurrentTrackedProcess = $CurrentProcessSnapshot |
                    Where-Object { [int]$_.ProcessId -eq $TrackedProcess.ProcessId } |
                    Select-Object -First 1

                if (
                    $null -ne $CurrentTrackedProcess -and
                    $CurrentTrackedProcess.CreationDate.ToUniversalTime() -eq $TrackedProcess.CreationDate
                )
                {
                    $TrackedProcess
                }
            }
        )

        if ($RootProcessHasExited -and $RemainingTrackedProcesses.Count -eq 0)
        {
            break
        }

        if ($RootProcessHasExited)
        {
            foreach ($RemainingTrackedProcess in $RemainingTrackedProcesses | Where-Object { -not $_.IsRoot })
            {
                try
                {
                    $CurrentTrackedProcess = $CurrentProcessSnapshot |
                        Where-Object { [int]$_.ProcessId -eq $RemainingTrackedProcess.ProcessId } |
                        Select-Object -First 1

                    if (
                        $null -ne $CurrentTrackedProcess -and
                        $CurrentTrackedProcess.CreationDate.ToUniversalTime() -eq $RemainingTrackedProcess.CreationDate
                    )
                    {
                        if ($TaskKillAvailable -and $ShouldAttemptTaskKill)
                        {
                            if ($TaskKillAttemptCount -lt $MaximumInitialTerminationAttempts)
                            {
                                $TaskKillAttemptCount++
                            }
                            $LastTaskKillAttemptAt = $Now
                            $null = Invoke-HPDCFTaskKillTree `
                                -TaskKillPath $TaskKillPath `
                                -TargetProcessId $RemainingTrackedProcess.ProcessId
                        }
                    }
                }
                catch
                {
                    Write-HPDCFProcessLog `
                        -LogAction $LogAction `
                        -Level 'WARNING' `
                        -Message "Unable to terminate tracked child process [$($RemainingTrackedProcess.ProcessId)]: $($_.Exception.Message)"
                }
            }
        }

        if (($TerminationAttempt % 30) -eq 0)
        {
            Write-HPDCFProcessLog `
                -LogAction $LogAction `
                -Level 'WARNING' `
                -Message "Still waiting for the timed-out HPIA process tree [$TargetProcessId] to exit; HPIA ownership remains held. After [$MaximumInitialTerminationAttempts] initial stop attempts, termination checks are throttled to every [$($TaskKillRetryInterval.TotalMinutes)] minutes. An unkillable process may require manual intervention or a reboot."
        }

        $SnapshotRetryDelay = if ($TerminationAttempt -ge $MaximumInitialTerminationAttempts) {
            $PassiveSnapshotIntervalSeconds
        }
        else {
            1
        }
        Start-Sleep -Seconds $SnapshotRetryDelay
    }

    Write-HPDCFProcessLog `
        -LogAction $LogAction `
        -Message "Timed-out process tree rooted at [$TargetProcessId] has exited."
}


function Invoke-HPDCFProcessWithTimeout
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$FilePath,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$ArgumentList,

        [Parameter(Mandatory)]
        [ValidateRange(1, 604800)]
        [int]$TimeoutSeconds,

        [ValidateSet('Normal', 'Hidden', 'Minimized', 'Maximized')]
        [string]$WindowStyle = 'Hidden',

        [scriptblock]$LogAction
    )

    $TimeoutMilliseconds = [int]([long]$TimeoutSeconds * 1000)
    $Process = $null
    $ProcessStartTime = [datetime]::MinValue

    try
    {
        $Process = Start-Process `
            -FilePath $FilePath `
            -ArgumentList $ArgumentList `
            -PassThru `
            -WindowStyle $WindowStyle `
            -ErrorAction Stop

        $CapturedProcessStartTime = Get-HPDCFProcessStartTime -Process $Process -LogAction $LogAction
        if ($null -ne $CapturedProcessStartTime)
        {
            $ProcessStartTime = $CapturedProcessStartTime
        }

        if (-not $Process.WaitForExit($TimeoutMilliseconds))
        {
            $TimeoutMessage = "Process [$FilePath] exceeded timeout of [$TimeoutSeconds] seconds."

            if ($null -ne $LogAction)
            {
                try
                {
                    & $LogAction -Message $TimeoutMessage -Level 'ERROR'
                }
                catch
                {
                }
            }

            Stop-HPDCFProcessTree `
                -Process $Process `
                -ProcessStartTime $ProcessStartTime `
                -LogAction $LogAction

            throw $TimeoutMessage
        }

        return [int]$Process.ExitCode
    }
    finally
    {
        if ($null -ne $Process)
        {
            $Process.Dispose()
        }
    }
}


function Get-HPIABaseVersion
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [string]$VersionString
    )

    if ($VersionString -match '^(\d+)\.(\d+)\.(\d+)')
    {
        return "$($Matches[1]).$($Matches[2]).$($Matches[3])"
    }

    throw "Unable to parse HP Image Assistant version: $VersionString"
}

function Invoke-HPDCFHPIAInstallOrUpdate
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [scriptblock]$LogAction
    )

    $DownloadPath = 'C:\HPIA'
    $InstallPath = 'C:\HPIA\HP Image Assistant'
    $StagingPath = 'C:\HPIA\HP Image Assistant.staging'
    $BackupPath = 'C:\HPIA\HP Image Assistant.backup'

    $HPIAExe = Join-Path -Path $InstallPath -ChildPath 'HPImageAssistant.exe'
    $StagingHPIAExe = Join-Path -Path $StagingPath -ChildPath 'HPImageAssistant.exe'
    $DownloadedSoftpaq = $null
    $PreviousInstallationBackedUp = $false

    try
    {
        & $LogAction -Message 'Starting HP Image Assistant version check.'

        foreach ($RequiredCommand in @(
            'Get-HPImageAssistantUpdateInfo',
            'Install-HPImageAssistant'
        ))
        {
            if (-not (Get-Command -Name $RequiredCommand -ErrorAction SilentlyContinue))
            {
                throw "Required HP CMSL command is not available: $RequiredCommand"
            }
        }

        $UpdateInfo = Get-HPImageAssistantUpdateInfo -ErrorAction Stop
        $LatestVersion = $UpdateInfo.Version.ToString()

        if ([string]::IsNullOrWhiteSpace($LatestVersion))
        {
            throw 'Get-HPImageAssistantUpdateInfo did not return a Version.'
        }

        $LatestBaseVersion = Get-HPIABaseVersion -VersionString $LatestVersion
        & $LogAction -Message "Latest HP Image Assistant version: [$LatestVersion]"

        if (Test-Path -LiteralPath $StagingPath)
        {
            & $LogAction -Message "Removing stale HP Image Assistant staging path: [$StagingPath]"
            Remove-Item -LiteralPath $StagingPath -Recurse -Force -ErrorAction Stop
        }

        if (Test-Path -LiteralPath $BackupPath -PathType Container)
        {
            if (Test-Path -LiteralPath $HPIAExe -PathType Leaf)
            {
                & $LogAction -Message "Removing stale HP Image Assistant backup because a valid active executable exists: [$BackupPath]"
                Remove-Item -LiteralPath $BackupPath -Recurse -Force -ErrorAction Stop
            }
            elseif (-not (Test-Path -LiteralPath $InstallPath))
            {
                & $LogAction -Message "Recovering HP Image Assistant from interrupted transaction backup: [$BackupPath]"
                Move-Item -LiteralPath $BackupPath -Destination $InstallPath -ErrorAction Stop

                if (-not (Test-Path -LiteralPath $HPIAExe -PathType Leaf))
                {
                    throw "HP Image Assistant recovery completed, but HPImageAssistant.exe was not found: $HPIAExe"
                }

                $RecoveredVersion =
                    (Get-Item -LiteralPath $HPIAExe -ErrorAction Stop).VersionInfo.FileVersion

                if ([string]::IsNullOrWhiteSpace($RecoveredVersion))
                {
                    throw 'Unable to read recovered HP Image Assistant version.'
                }

                & $LogAction -Message "HP Image Assistant recovery succeeded. Restored version: [$RecoveredVersion]"
            }
            else
            {
                throw "HP Image Assistant transaction state is ambiguous. Active path exists without HPImageAssistant.exe while backup path also exists. Active: [$InstallPath]; backup: [$BackupPath]"
            }
        }

        $InstallRequired = $true

        if (Test-Path -LiteralPath $HPIAExe -PathType Leaf)
        {
            $HPIAFile = Get-Item -LiteralPath $HPIAExe -ErrorAction Stop
            $InstalledVersion = $HPIAFile.VersionInfo.FileVersion

            if ([string]::IsNullOrWhiteSpace($InstalledVersion))
            {
                throw 'Unable to read installed HP Image Assistant version.'
            }

            $InstalledBaseVersion = Get-HPIABaseVersion -VersionString $InstalledVersion
            & $LogAction -Message "Installed HP Image Assistant version: [$InstalledVersion]"

            if ($InstalledBaseVersion -eq $LatestBaseVersion)
            {
                & $LogAction -Message 'HP Image Assistant is already up to date.'
                $InstallRequired = $false
            }
            else
            {
                & $LogAction -Message "HP Image Assistant update required. Installed release: [$InstalledBaseVersion]; latest release: [$LatestBaseVersion]"
            }
        }
        else
        {
            & $LogAction -Message 'HP Image Assistant is not installed.' -Level 'WARNING'
        }

        if (-not $InstallRequired)
        {
            return
        }

        if (-not (Test-Path -LiteralPath $DownloadPath -PathType Container))
        {
            New-Item -Path $DownloadPath -ItemType Directory -Force -ErrorAction Stop | Out-Null
            & $LogAction -Message "Created HP Image Assistant download folder: [$DownloadPath]"
        }

        $StaleSoftpaqs =
            Get-ChildItem -LiteralPath $DownloadPath -Filter 'hp-hpia-*.exe' -File -ErrorAction SilentlyContinue

        foreach ($StaleSoftpaq in $StaleSoftpaqs)
        {
            & $LogAction -Message "Removing stale HP Image Assistant SoftPaq: [$($StaleSoftpaq.FullName)]"
            Remove-Item -LiteralPath $StaleSoftpaq.FullName -Force -ErrorAction Stop
        }

        & $LogAction -Message "Downloading HP Image Assistant [$LatestVersion] to: [$DownloadPath]"

        $DownloadParams = @{
            DestinationPath = $DownloadPath
            ErrorAction = 'Stop'
        }

        $DownloadOutput = Install-HPImageAssistant @DownloadParams 2>&1

        foreach ($OutputLine in $DownloadOutput)
        {
            if ($null -ne $OutputLine -and -not [string]::IsNullOrWhiteSpace($OutputLine.ToString()))
            {
                & $LogAction -Message "Install-HPImageAssistant: $($OutputLine.ToString())"
            }
        }

        $ExpectedSoftpaq =
            Join-Path -Path $DownloadPath -ChildPath "hp-hpia-$LatestVersion.exe"

        if (Test-Path -LiteralPath $ExpectedSoftpaq -PathType Leaf)
        {
            $DownloadedSoftpaq =
                Get-Item -LiteralPath $ExpectedSoftpaq -ErrorAction Stop
        }
        else
        {
            $DownloadedSoftpaq =
                Get-ChildItem -LiteralPath $DownloadPath -Filter 'hp-hpia-*.exe' -File -ErrorAction SilentlyContinue |
                Sort-Object -Property LastWriteTime -Descending |
                Select-Object -First 1
        }

        if ($null -eq $DownloadedSoftpaq)
        {
            throw "Downloaded HP Image Assistant SoftPaq was not found in: $DownloadPath"
        }

        & $LogAction -Message "Downloaded HP Image Assistant SoftPaq: [$($DownloadedSoftpaq.FullName)]"

        New-Item -Path $StagingPath -ItemType Directory -Force -ErrorAction Stop | Out-Null
        & $LogAction -Message "Created HP Image Assistant staging folder: [$StagingPath]"

        $ExtractArgumentString = '/s /e /f "{0}"' -f $StagingPath

        & $LogAction -Message "Extracting HP Image Assistant to staging path: [$StagingPath]"

        $ExtractExitCode = Invoke-HPDCFProcessWithTimeout `
            -FilePath $DownloadedSoftpaq.FullName `
            -ArgumentList $ExtractArgumentString `
            -TimeoutSeconds (90 * 60) `
            -WindowStyle Hidden `
            -LogAction $LogAction

        & $LogAction -Message "HP Image Assistant extractor exit code: [$ExtractExitCode]"

        # The HPIA SoftPaq self-extracting wrapper may return a non-zero exit code
        # even when the requested payload was extracted successfully. Do not use the
        # wrapper exit code as the extraction success criterion. Validate the staged
        # HPImageAssistant.exe and its release version instead.

        if (-not (Test-Path -LiteralPath $StagingHPIAExe -PathType Leaf))
        {
            throw "HPImageAssistant.exe was not found after staging extraction: $StagingHPIAExe"
        }

        $StagingHPIAFile =
            Get-Item -LiteralPath $StagingHPIAExe -ErrorAction Stop

        $StagingVersion = $StagingHPIAFile.VersionInfo.FileVersion

        if ([string]::IsNullOrWhiteSpace($StagingVersion))
        {
            throw 'Unable to read staged HP Image Assistant version.'
        }

        $StagingBaseVersion =
            Get-HPIABaseVersion -VersionString $StagingVersion

        & $LogAction -Message "Staged HP Image Assistant version: [$StagingVersion]"

        if ($StagingBaseVersion -ne $LatestBaseVersion)
        {
            throw "Staged version [$StagingVersion] does not match expected release [$LatestVersion]."
        }

        & $LogAction -Message 'Staged HP Image Assistant validation succeeded.'

        if (Test-Path -LiteralPath $InstallPath -PathType Container)
        {
            & $LogAction -Message "Moving current HP Image Assistant installation to backup path: [$BackupPath]"
            Move-Item -LiteralPath $InstallPath -Destination $BackupPath -ErrorAction Stop
            $PreviousInstallationBackedUp = $true
        }

        & $LogAction -Message "Promoting staged HP Image Assistant installation to active path: [$InstallPath]"
        Move-Item -LiteralPath $StagingPath -Destination $InstallPath -ErrorAction Stop

        if (-not (Test-Path -LiteralPath $HPIAExe -PathType Leaf))
        {
            throw "HPImageAssistant.exe was not found after promotion: $HPIAExe"
        }

        $HPIAFile =
            Get-Item -LiteralPath $HPIAExe -ErrorAction Stop

        $InstalledVersion = $HPIAFile.VersionInfo.FileVersion

        if ([string]::IsNullOrWhiteSpace($InstalledVersion))
        {
            throw 'Unable to read installed HP Image Assistant version after promotion.'
        }

        $InstalledBaseVersion =
            Get-HPIABaseVersion -VersionString $InstalledVersion

        & $LogAction -Message "Installed HP Image Assistant version after promotion: [$InstalledVersion]"

        if ($InstalledBaseVersion -ne $LatestBaseVersion)
        {
            throw "Installed version [$InstalledVersion] does not match expected release [$LatestVersion] after promotion."
        }

        & $LogAction -Message 'Promoted HP Image Assistant validation succeeded.'

        if (Test-Path -LiteralPath $BackupPath)
        {
            & $LogAction -Message "Removing HP Image Assistant backup after successful promotion: [$BackupPath]"
            Remove-Item -LiteralPath $BackupPath -Recurse -Force -ErrorAction Stop
            $PreviousInstallationBackedUp = $false
        }

        if (Test-Path -LiteralPath $DownloadedSoftpaq.FullName -PathType Leaf)
        {
            & $LogAction -Message "Removing downloaded HP Image Assistant SoftPaq: [$($DownloadedSoftpaq.FullName)]"
            Remove-Item -LiteralPath $DownloadedSoftpaq.FullName -Force -ErrorAction Stop
        }

        & $LogAction -Message 'HP Image Assistant successfully installed/updated transactionally.'
    }
    catch
    {
        $OriginalError = $_

        & $LogAction `
            -Message "HP Image Assistant installation/update failed: $($OriginalError.Exception.Message)" `
            -Level 'ERROR'

        if ($PreviousInstallationBackedUp -and (Test-Path -LiteralPath $BackupPath -PathType Container))
        {
            try
            {
                & $LogAction -Message 'Attempting HP Image Assistant rollback.'

                if (Test-Path -LiteralPath $InstallPath)
                {
                    & $LogAction -Message "Removing failed promoted HP Image Assistant installation: [$InstallPath]"
                    Remove-Item -LiteralPath $InstallPath -Recurse -Force -ErrorAction Stop
                }

                Move-Item -LiteralPath $BackupPath -Destination $InstallPath -ErrorAction Stop

                if (-not (Test-Path -LiteralPath $HPIAExe -PathType Leaf))
                {
                    throw "Rollback completed, but HPImageAssistant.exe was not found: $HPIAExe"
                }

                $RollbackVersion =
                    (Get-Item -LiteralPath $HPIAExe -ErrorAction Stop).VersionInfo.FileVersion

                & $LogAction -Message "HP Image Assistant rollback succeeded. Restored version: [$RollbackVersion]"
            }
            catch
            {
                & $LogAction `
                    -Message "HP Image Assistant rollback failed: $($_.Exception.Message)" `
                    -Level 'ERROR'
            }
        }

        if (Test-Path -LiteralPath $StagingPath)
        {
            try
            {
                Remove-Item -LiteralPath $StagingPath -Recurse -Force -ErrorAction Stop
                & $LogAction -Message "Removed HP Image Assistant staging path after failure: [$StagingPath]"
            }
            catch
            {
                & $LogAction `
                    -Message "Unable to remove HP Image Assistant staging path after failure: $($_.Exception.Message)" `
                    -Level 'WARNING'
            }
        }

        throw $OriginalError
    }

    & $LogAction -Message "HP Image Assistant executable path: [$HPIAExe]"
}

Export-ModuleMember -Function @(
    'Invoke-HPDCFHPIAInstallOrUpdate',
    'Invoke-HPDCFProcessWithTimeout',
    'Stop-HPDCFProcessTree',
    'Get-HPDCFProcessStartTime',
    'Get-HPDCFHPIAJsonReportState',
    'Find-HPDCFLatestHPIAReport'
)
