<#
.SYNOPSIS
    HP Driver Compliance Framework - Shared State Management Module

.DESCRIPTION
    Provides deterministic decisions for deployment state recovery,
    pending-snapshot protection, and snapshot artifact retention.
    The module does not perform registry
    access or remove files; callers retain responsibility for side effects.

.FUNCTIONS
    Get-HPDCFDeploymentActiveRecoveryDecision
        Determines whether a deployment ownership flag is safe to recover.

    Get-HPDCFDeferredSnapshotRecoveryDecision
        Determines whether an unavailable deferred snapshot is safe to clear.

    Get-HPDCFForceRunSnapshotDecision
        Prevents ForceRun from replacing a snapshot referenced by a pending handoff.

    Get-HPDCFDeploymentRetryDecision
        Applies a snapshot-specific cap to automatic deployment attempts.

    Get-HPDCFSnapshotRetentionPlan
        Groups snapshot artifacts by period, protects pending handoff snapshots,
        and returns retained and expired groups ordered by evaluation activity.

.INPUTS
    Deployment state values, a current timestamp, and snapshot artifact paths.

.OUTPUTS
    Decision and retention-plan objects.

.NOTES
    A deployment flag is recoverable only when it has no defer state, no
    running PSADT process, and a valid creation timestamp older than the
    configured threshold. Missing deferred snapshots are recoverable only
    after the configured threshold and when PSADT is not running. Snapshot
    retention protects pending handoff execution IDs. Ordering uses recorded
    marker/manifest timestamps and file timestamps only as a fallback.
    Deployment retry decisions are scoped to a snapshot execution ID; an
    explicit ForceRun may override the automatic attempt limit.
#>

function Get-HPDCFDeploymentActiveRecoveryDecision
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$CreatedAt,

        [Parameter(Mandatory)]
        [bool]$DeferStatePresent,

        [Parameter(Mandatory)]
        [bool]$PSADTBusy,

        [datetimeoffset]$Now = [datetimeoffset]::UtcNow,

        [ValidateRange(1, 8760)]
        [int]$StaleAfterHours = 24
    )

    if ($DeferStatePresent)
    {
        return [PSCustomObject]@{
            Recover = $false
            Reason  = 'DeferStatePresent'
            Age     = $null
        }
    }

    if ($PSADTBusy)
    {
        return [PSCustomObject]@{
            Recover = $false
            Reason  = 'PSADTBusy'
            Age     = $null
        }
    }

    $ParsedCreatedAt = [datetimeoffset]::MinValue
    $CreatedAtIsValid = [datetimeoffset]::TryParse(
        $CreatedAt,
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::None,
        [ref]$ParsedCreatedAt
    )

    if (-not $CreatedAtIsValid)
    {
        return [PSCustomObject]@{
            Recover = $false
            Reason  = 'InvalidCreatedAt'
            Age     = $null
        }
    }

    $Age = $Now - $ParsedCreatedAt

    if ($Age.TotalSeconds -lt 0)
    {
        return [PSCustomObject]@{
            Recover = $false
            Reason  = 'CreatedAtInFuture'
            Age     = $Age
        }
    }

    if ($Age.TotalHours -lt $StaleAfterHours)
    {
        return [PSCustomObject]@{
            Recover = $false
            Reason  = 'BelowStaleThreshold'
            Age     = $Age
        }
    }

    return [PSCustomObject]@{
        Recover = $true
        Reason  = 'StaleDeploymentFlag'
        Age     = $Age
    }
}


function Get-HPDCFDeferredSnapshotRecoveryDecision
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$CreatedAt,

        [Parameter(Mandatory)]
        [bool]$DeferStatePresent,

        [Parameter(Mandatory)]
        [bool]$PSADTBusy,

        [Parameter(Mandatory)]
        [bool]$SnapshotAvailable,

        [datetimeoffset]$Now = [datetimeoffset]::UtcNow,

        [ValidateRange(1, 8760)]
        [int]$StaleAfterHours = 24
    )

    if (-not $DeferStatePresent)
    {
        return [PSCustomObject]@{
            Recover = $false
            Reason  = 'DeferStateAbsent'
            Age     = $null
        }
    }

    if ($PSADTBusy)
    {
        return [PSCustomObject]@{
            Recover = $false
            Reason  = 'PSADTBusy'
            Age     = $null
        }
    }

    if ($SnapshotAvailable)
    {
        return [PSCustomObject]@{
            Recover = $false
            Reason  = 'SnapshotAvailable'
            Age     = $null
        }
    }

    $ParsedCreatedAt = [datetimeoffset]::MinValue
    $CreatedAtIsValid = [datetimeoffset]::TryParse(
        $CreatedAt,
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::None,
        [ref]$ParsedCreatedAt
    )

    if (-not $CreatedAtIsValid)
    {
        return [PSCustomObject]@{
            Recover = $false
            Reason  = 'InvalidCreatedAt'
            Age     = $null
        }
    }

    $Age = $Now - $ParsedCreatedAt

    if ($Age.TotalSeconds -lt 0)
    {
        return [PSCustomObject]@{
            Recover = $false
            Reason  = 'CreatedAtInFuture'
            Age     = $Age
        }
    }

    if ($Age.TotalHours -lt $StaleAfterHours)
    {
        return [PSCustomObject]@{
            Recover = $false
            Reason  = 'BelowStaleThreshold'
            Age     = $Age
        }
    }

    return [PSCustomObject]@{
        Recover = $true
        Reason  = 'StaleDeferredSnapshot'
        Age     = $Age
    }
}


function Get-HPDCFForceRunSnapshotDecision
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [bool]$ForceRun,

        [Parameter(Mandatory)]
        [bool]$HandoffRequestPresent,

        [Parameter(Mandatory)]
        [bool]$HandoffRequestValid,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$PendingSnapshotExecutionId,

        [Parameter(Mandatory)]
        [bool]$CurrentManifestPresent,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$CurrentManifestExecutionId
    )

    if (-not $ForceRun)
    {
        return [PSCustomObject]@{
            PreventOverwrite = $false
            Reason           = 'NotForceRun'
        }
    }

    if (-not $HandoffRequestPresent)
    {
        return [PSCustomObject]@{
            PreventOverwrite = $false
            Reason           = 'NoPendingHandoff'
        }
    }

    if (-not $CurrentManifestPresent)
    {
        return [PSCustomObject]@{
            PreventOverwrite = $false
            Reason           = 'NoCurrentManifest'
        }
    }

    if (
        -not $HandoffRequestValid -or
        [string]::IsNullOrWhiteSpace($PendingSnapshotExecutionId)
    )
    {
        return [PSCustomObject]@{
            PreventOverwrite = $true
            Reason           = 'HandoffRequestUnverified'
        }
    }

    if ([string]::IsNullOrWhiteSpace($CurrentManifestExecutionId))
    {
        return [PSCustomObject]@{
            PreventOverwrite = $true
            Reason           = 'CurrentManifestUnverified'
        }
    }

    if ($PendingSnapshotExecutionId -eq $CurrentManifestExecutionId)
    {
        return [PSCustomObject]@{
            PreventOverwrite = $true
            Reason           = 'PendingSnapshotWouldBeOverwritten'
        }
    }

    return [PSCustomObject]@{
        PreventOverwrite = $false
        Reason           = 'HandoffReferencesDifferentSnapshot'
    }
}


function Get-HPDCFDeploymentRetryDecision
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$SnapshotExecutionId,

        [AllowEmptyString()]
        [string]$RetrySnapshotExecutionId = '',

        [ValidateRange(0, 1000)]
        [int]$AttemptCount = 0,

        [bool]$RetryStateValid = $true,

        [bool]$ForceRun = $false,

        [ValidateRange(1, 100)]
        [int]$MaximumAttempts = 3
    )

    if (-not $RetryStateValid -and -not $ForceRun)
    {
        return [PSCustomObject]@{
            Allowed          = $false
            Reason           = 'RetryStateInvalid'
            AttemptCount     = $null
            NextAttemptNumber = $null
        }
    }

    if (
        [string]::IsNullOrWhiteSpace($RetrySnapshotExecutionId) -or
        $RetrySnapshotExecutionId -ne $SnapshotExecutionId
    )
    {
        $EffectiveAttemptCount = 0
    }
    else
    {
        $EffectiveAttemptCount = $AttemptCount
    }

    if ($ForceRun)
    {
        return [PSCustomObject]@{
            Allowed           = $true
            Reason            = 'ForceRunOverride'
            AttemptCount      = $EffectiveAttemptCount
            NextAttemptNumber = $EffectiveAttemptCount + 1
        }
    }

    if ($EffectiveAttemptCount -ge $MaximumAttempts)
    {
        return [PSCustomObject]@{
            Allowed           = $false
            Reason            = 'RetryLimitReached'
            AttemptCount      = $EffectiveAttemptCount
            NextAttemptNumber = $null
        }
    }

    return [PSCustomObject]@{
        Allowed           = $true
        Reason            = if ($EffectiveAttemptCount -eq 0) { 'NewSnapshot' } else { 'AttemptAvailable' }
        AttemptCount      = $EffectiveAttemptCount
        NextAttemptNumber = $EffectiveAttemptCount + 1
    }
}

function Get-HPDCFSnapshotRetentionPlan
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [string]$SnapshotFolder,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ArtifactPrefix,

        [Parameter(Mandatory)]
        [ValidateRange(1, 100000)]
        [int]$RetentionCount,

        [string[]]$ProtectedExecutionIds = @()
    )

    $GroupsByPeriod = @{}
    $ProtectedExecutionIdSet = @{}
    foreach ($ProtectedExecutionId in $ProtectedExecutionIds)
    {
        if (-not [string]::IsNullOrWhiteSpace($ProtectedExecutionId))
        {
            $ProtectedExecutionIdSet[$ProtectedExecutionId] = $true
        }
    }

    $ArtifactPattern = '^{0}-(?<Period>.+)\.(?<Artifact>manifest\.json|splist\.txt|success|failed|deployed)$' -f [regex]::Escape($ArtifactPrefix)

    if (Test-Path -LiteralPath $SnapshotFolder -PathType Container)
    {
        foreach ($ArtifactFile in @(
            Get-ChildItem -LiteralPath $SnapshotFolder -File -ErrorAction SilentlyContinue
        ))
        {
            if ($ArtifactFile.Name -notmatch $ArtifactPattern)
            {
                continue
            }

            $PeriodId = $Matches.Period
            $ArtifactType = $Matches.Artifact

            if (-not $GroupsByPeriod.ContainsKey($PeriodId))
            {
                $GroupsByPeriod[$PeriodId] = [PSCustomObject]@{
                    PeriodId           = $PeriodId
                    Files              = @()
                    ExecutionId        = ''
                    IsProtected        = $false
                    ActivityTimestamp  = [datetimeoffset]::MinValue
                    FallbackTimestamp  = [datetimeoffset]::MinValue
                }
            }

            $Group = $GroupsByPeriod[$PeriodId]
            $Group.Files += $ArtifactFile

            $FileTimestamp = [datetimeoffset]$ArtifactFile.LastWriteTimeUtc
            if ($FileTimestamp -gt $Group.FallbackTimestamp)
            {
                $Group.FallbackTimestamp = $FileTimestamp
            }

            $TimestampText = $null

            if ($ArtifactType -eq 'manifest.json')
            {
                try
                {
                    $Manifest = Get-Content -LiteralPath $ArtifactFile.FullName -Raw -ErrorAction Stop |
                        ConvertFrom-Json -ErrorAction Stop

                    $TimestampText = [string]$Manifest.Timestamp
                    $Group.ExecutionId = [string]$Manifest.ExecutionId
                    $Group.IsProtected = (
                        -not [string]::IsNullOrWhiteSpace($Group.ExecutionId) -and
                        $ProtectedExecutionIdSet.ContainsKey($Group.ExecutionId)
                    )
                }
                catch
                {
                    $TimestampText = $null
                }
            }
            elseif ($ArtifactType -in @('success', 'failed'))
            {
                try
                {
                    foreach ($Line in Get-Content -LiteralPath $ArtifactFile.FullName -ErrorAction Stop)
                    {
                        if ($Line -match '^Timestamp=(?<Value>.+)$')
                        {
                            $TimestampText = $Matches.Value
                            break
                        }
                    }
                }
                catch
                {
                    $TimestampText = $null
                }
            }

            if (-not [string]::IsNullOrWhiteSpace($TimestampText))
            {
                $MetadataTimestamp = [datetimeoffset]::MinValue
                $TimestampIsValid = [datetimeoffset]::TryParse(
                    $TimestampText,
                    [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::None,
                    [ref]$MetadataTimestamp
                )

                if (
                    $TimestampIsValid -and
                    $MetadataTimestamp -gt $Group.ActivityTimestamp
                )
                {
                    $Group.ActivityTimestamp = $MetadataTimestamp
                }
            }
        }
    }

    foreach ($Group in $GroupsByPeriod.Values)
    {
        if ($Group.ActivityTimestamp -eq [datetimeoffset]::MinValue)
        {
            $Group.ActivityTimestamp = $Group.FallbackTimestamp
        }

        $Group.Files = @($Group.Files | Sort-Object -Property Name)
    }

    $SortProperties = @(
        @{ Expression = { $_.ActivityTimestamp }; Descending = $true }
        @{ Expression = { $_.PeriodId }; Descending = $true }
    )

    $OrderedGroups = @(
        $GroupsByPeriod.Values |
            Sort-Object -Property $SortProperties
    )

    $RecentPeriodIds = @(
        $OrderedGroups |
            Select-Object -First $RetentionCount |
            ForEach-Object { $_.PeriodId }
    )

    $RetainedGroups = @(
        $OrderedGroups |
            Where-Object {
                ($RecentPeriodIds -contains $_.PeriodId) -or
                $_.IsProtected
            }
    )

    $ProtectedGroups = @($OrderedGroups | Where-Object { $_.IsProtected })
    $AvailableExecutionIds = @(
        $OrderedGroups |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_.ExecutionId) } |
            ForEach-Object { $_.ExecutionId }
    )
    $UnresolvedProtectedExecutionIds = @(
        $ProtectedExecutionIds |
            Where-Object {
                -not [string]::IsNullOrWhiteSpace($_) -and
                $AvailableExecutionIds -notcontains $_
            }
    )

    if ($UnresolvedProtectedExecutionIds.Count -gt 0)
    {
        return [PSCustomObject]@{
            TotalGroups                    = $OrderedGroups.Count
            RetainedGroups                 = $OrderedGroups
            ExpiredGroups                  = @()
            ProtectedGroups                = $ProtectedGroups
            UnresolvedProtectedExecutionIds = $UnresolvedProtectedExecutionIds
        }
    }

    $ExpiredGroups = @(
        $OrderedGroups |
            Where-Object {
                ($RecentPeriodIds -notcontains $_.PeriodId) -and
                -not $_.IsProtected
            }
    )

    return [PSCustomObject]@{
        TotalGroups                     = $OrderedGroups.Count
        RetainedGroups                  = $RetainedGroups
        ExpiredGroups                   = $ExpiredGroups
        ProtectedGroups                 = $ProtectedGroups
        UnresolvedProtectedExecutionIds = @()
    }
}
Export-ModuleMember -Function @(
    'Get-HPDCFDeploymentActiveRecoveryDecision',
    'Get-HPDCFDeferredSnapshotRecoveryDecision',
    'Get-HPDCFForceRunSnapshotDecision',
    'Get-HPDCFDeploymentRetryDecision',
    'Get-HPDCFSnapshotRetentionPlan'
)
