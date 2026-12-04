BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\src\HP-DCF\SupportFiles\Automation\HPDCFStateManagement.psm1'
    Import-Module -Name $modulePath -Force -ErrorAction Stop
}

Describe 'Get-HPDCFDeploymentActiveRecoveryDecision' {
    BeforeAll {
        $now = [datetimeoffset]::Parse('2026-12-02T12:00:00+00:00')
    }

    It 'recovers a deployment flag at the stale threshold when no defer state or PSADT process exists' {
        $decision = Get-HPDCFDeploymentActiveRecoveryDecision `
            -CreatedAt '2026-12-01T12:00:00+00:00' `
            -DeferStatePresent $false `
            -PSADTBusy $false `
            -Now $now `
            -StaleAfterHours 24

        $decision.Recover | Should -Be $true
        $decision.Reason | Should -Be 'StaleDeploymentFlag'
    }

    It 'keeps a deployment flag younger than the stale threshold' {
        $decision = Get-HPDCFDeploymentActiveRecoveryDecision `
            -CreatedAt '2026-12-02T11:00:00+00:00' `
            -DeferStatePresent $false `
            -PSADTBusy $false `
            -Now $now `
            -StaleAfterHours 24

        $decision.Recover | Should -Be $false
        $decision.Reason | Should -Be 'BelowStaleThreshold'
    }

    It 'never recovers an active defer state even when the flag is old' {
        $decision = Get-HPDCFDeploymentActiveRecoveryDecision `
            -CreatedAt '2026-12-01T00:00:00+00:00' `
            -DeferStatePresent $true `
            -PSADTBusy $false `
            -Now $now `
            -StaleAfterHours 24

        $decision.Recover | Should -Be $false
        $decision.Reason | Should -Be 'DeferStatePresent'
    }

    It 'never recovers while a PSADT process is running' {
        $decision = Get-HPDCFDeploymentActiveRecoveryDecision `
            -CreatedAt '2026-12-01T00:00:00+00:00' `
            -DeferStatePresent $false `
            -PSADTBusy $true `
            -Now $now `
            -StaleAfterHours 24

        $decision.Recover | Should -Be $false
        $decision.Reason | Should -Be 'PSADTBusy'
    }

    It 'fails closed when the creation timestamp cannot be parsed' {
        $decision = Get-HPDCFDeploymentActiveRecoveryDecision `
            -CreatedAt 'not-a-timestamp' `
            -DeferStatePresent $false `
            -PSADTBusy $false `
            -Now $now `
            -StaleAfterHours 24

        $decision.Recover | Should -Be $false
        $decision.Reason | Should -Be 'InvalidCreatedAt'
    }
}

Describe 'Get-HPDCFDeferredSnapshotRecoveryDecision' {
    BeforeAll {
        $now = [datetimeoffset]::Parse('2026-12-03T12:00:00+00:00')
    }

    It 'recovers an unavailable deferred snapshot at the stale threshold' {
        $parameters = @{
            CreatedAt = '2026-12-02T12:00:00+00:00'
            DeferStatePresent = $true
            PSADTBusy = $false
            SnapshotAvailable = $false
            Now = $now
            StaleAfterHours = 24
        }
        $decision = Get-HPDCFDeferredSnapshotRecoveryDecision @parameters

        $decision.Recover | Should -Be $true
        $decision.Reason | Should -Be 'StaleDeferredSnapshot'
    }

    It 'keeps a recently unavailable deferred snapshot' {
        $parameters = @{
            CreatedAt = '2026-12-02T13:00:00+00:00'
            DeferStatePresent = $true
            PSADTBusy = $false
            SnapshotAvailable = $false
            Now = $now
            StaleAfterHours = 24
        }
        $decision = Get-HPDCFDeferredSnapshotRecoveryDecision @parameters

        $decision.Recover | Should -Be $false
        $decision.Reason | Should -Be 'BelowStaleThreshold'
    }

    It 'does not clear an unavailable snapshot while PSADT is running' {
        $parameters = @{
            CreatedAt = '2026-12-01T12:00:00+00:00'
            DeferStatePresent = $true
            PSADTBusy = $true
            SnapshotAvailable = $false
            Now = $now
            StaleAfterHours = 24
        }
        $decision = Get-HPDCFDeferredSnapshotRecoveryDecision @parameters

        $decision.Recover | Should -Be $false
        $decision.Reason | Should -Be 'PSADTBusy'
    }

    It 'keeps defer state whenever the source snapshot is available' {
        $parameters = @{
            CreatedAt = '2026-12-01T12:00:00+00:00'
            DeferStatePresent = $true
            PSADTBusy = $false
            SnapshotAvailable = $true
            Now = $now
            StaleAfterHours = 24
        }
        $decision = Get-HPDCFDeferredSnapshotRecoveryDecision @parameters

        $decision.Recover | Should -Be $false
        $decision.Reason | Should -Be 'SnapshotAvailable'
    }

    It 'fails closed when the defer request timestamp is invalid' {
        $parameters = @{
            CreatedAt = 'not-a-timestamp'
            DeferStatePresent = $true
            PSADTBusy = $false
            SnapshotAvailable = $false
            Now = $now
            StaleAfterHours = 24
        }
        $decision = Get-HPDCFDeferredSnapshotRecoveryDecision @parameters

        $decision.Recover | Should -Be $false
        $decision.Reason | Should -Be 'InvalidCreatedAt'
    }
}


Describe 'Get-HPDCFForceRunSnapshotDecision' {
    It 'prevents ForceRun from replacing the snapshot referenced by a pending handoff' {
        $parameters = @{
            ForceRun = $true
            HandoffRequestPresent = $true
            HandoffRequestValid = $true
            PendingSnapshotExecutionId = 'pending-id'
            CurrentManifestPresent = $true
            CurrentManifestExecutionId = 'pending-id'
        }
        $decision = Get-HPDCFForceRunSnapshotDecision @parameters

        $decision.PreventOverwrite | Should -Be $true
        $decision.Reason | Should -Be 'PendingSnapshotWouldBeOverwritten'
    }

    It 'allows ForceRun when the pending request references another snapshot' {
        $parameters = @{
            ForceRun = $true
            HandoffRequestPresent = $true
            HandoffRequestValid = $true
            PendingSnapshotExecutionId = 'pending-id'
            CurrentManifestPresent = $true
            CurrentManifestExecutionId = 'current-id'
        }
        $decision = Get-HPDCFForceRunSnapshotDecision @parameters

        $decision.PreventOverwrite | Should -Be $false
        $decision.Reason | Should -Be 'HandoffReferencesDifferentSnapshot'
    }

    It 'fails closed when an unreadable handoff could reference the current snapshot' {
        $parameters = @{
            ForceRun = $true
            HandoffRequestPresent = $true
            HandoffRequestValid = $false
            PendingSnapshotExecutionId = ''
            CurrentManifestPresent = $true
            CurrentManifestExecutionId = 'current-id'
        }
        $decision = Get-HPDCFForceRunSnapshotDecision @parameters

        $decision.PreventOverwrite | Should -Be $true
        $decision.Reason | Should -Be 'HandoffRequestUnverified'
    }

    It 'allows ForceRun when there is no pending handoff' {
        $parameters = @{
            ForceRun = $true
            HandoffRequestPresent = $false
            HandoffRequestValid = $false
            PendingSnapshotExecutionId = ''
            CurrentManifestPresent = $true
            CurrentManifestExecutionId = 'current-id'
        }
        $decision = Get-HPDCFForceRunSnapshotDecision @parameters

        $decision.PreventOverwrite | Should -Be $false
        $decision.Reason | Should -Be 'NoPendingHandoff'
    }

    It 'does not restrict ordinary evaluation runs' {
        $parameters = @{
            ForceRun = $false
            HandoffRequestPresent = $true
            HandoffRequestValid = $true
            PendingSnapshotExecutionId = 'pending-id'
            CurrentManifestPresent = $true
            CurrentManifestExecutionId = 'pending-id'
        }
        $decision = Get-HPDCFForceRunSnapshotDecision @parameters

        $decision.PreventOverwrite | Should -Be $false
        $decision.Reason | Should -Be 'NotForceRun'
    }
}


Describe 'Get-HPDCFDeploymentRetryDecision' {
    It 'allows the first attempt for a new snapshot' {
        $decision = Get-HPDCFDeploymentRetryDecision `
            -SnapshotExecutionId 'snapshot-new' `
            -RetrySnapshotExecutionId '' `
            -AttemptCount 0 `
            -MaximumAttempts 3

        $decision.Allowed | Should -Be $true
        $decision.Reason | Should -Be 'NewSnapshot'
        $decision.NextAttemptNumber | Should -Be 1
    }

    It 'allows attempts below the snapshot limit' {
        $decision = Get-HPDCFDeploymentRetryDecision `
            -SnapshotExecutionId 'snapshot-current' `
            -RetrySnapshotExecutionId 'snapshot-current' `
            -AttemptCount 2 `
            -MaximumAttempts 3

        $decision.Allowed | Should -Be $true
        $decision.Reason | Should -Be 'AttemptAvailable'
        $decision.NextAttemptNumber | Should -Be 3
    }

    It 'blocks automatic attempts after the snapshot limit is reached' {
        $decision = Get-HPDCFDeploymentRetryDecision `
            -SnapshotExecutionId 'snapshot-current' `
            -RetrySnapshotExecutionId 'snapshot-current' `
            -AttemptCount 3 `
            -MaximumAttempts 3

        $decision.Allowed | Should -Be $false
        $decision.Reason | Should -Be 'RetryLimitReached'
        $decision.AttemptCount | Should -Be 3
    }

    It 'resets the effective count when a different snapshot is selected' {
        $decision = Get-HPDCFDeploymentRetryDecision `
            -SnapshotExecutionId 'snapshot-new' `
            -RetrySnapshotExecutionId 'snapshot-old' `
            -AttemptCount 3 `
            -MaximumAttempts 3

        $decision.Allowed | Should -Be $true
        $decision.Reason | Should -Be 'NewSnapshot'
        $decision.NextAttemptNumber | Should -Be 1
    }

    It 'allows an explicit ForceRun to override the automatic retry limit' {
        $decision = Get-HPDCFDeploymentRetryDecision `
            -SnapshotExecutionId 'snapshot-current' `
            -RetrySnapshotExecutionId 'snapshot-current' `
            -AttemptCount 3 `
            -ForceRun $true `
            -MaximumAttempts 3

        $decision.Allowed | Should -Be $true
        $decision.Reason | Should -Be 'ForceRunOverride'
        $decision.NextAttemptNumber | Should -Be 4
    }

    It 'fails closed for invalid retry state unless ForceRun is explicit' {
        $blockedDecision = Get-HPDCFDeploymentRetryDecision `
            -SnapshotExecutionId 'snapshot-current' `
            -RetryStateValid $false

        $blockedDecision.Allowed | Should -Be $false
        $blockedDecision.Reason | Should -Be 'RetryStateInvalid'

        $overrideDecision = Get-HPDCFDeploymentRetryDecision `
            -SnapshotExecutionId 'snapshot-current' `
            -RetryStateValid $false `
            -ForceRun $true

        $overrideDecision.Allowed | Should -Be $true
        $overrideDecision.Reason | Should -Be 'ForceRunOverride'
        $overrideDecision.NextAttemptNumber | Should -Be 1
    }
}

Describe 'Get-HPDCFSnapshotRetentionPlan' {
    It 'retains a pending deployment snapshot in addition to the newest retention groups' {
        $snapshotFolder = Join-Path $TestDrive 'ProtectedSnapshots'
        New-Item -Path $snapshotFolder -ItemType Directory -Force | Out-Null

        $pendingManifest = Join-Path $snapshotFolder 'Evaluation-2025-W01.manifest.json'
        Set-Content -LiteralPath $pendingManifest -Value (@{
            Timestamp = '2025-01-01T10:00:00+00:00'
            ExecutionId = 'pending-execution'
        } | ConvertTo-Json) -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $snapshotFolder 'Evaluation-2025-W01.splist.txt') -Value '12345' -Encoding ASCII

        $newestManifest = Join-Path $snapshotFolder 'Evaluation-2025-W02.manifest.json'
        Set-Content -LiteralPath $newestManifest -Value (@{
            Timestamp = '2025-02-01T10:00:00+00:00'
            ExecutionId = 'newest-execution'
        } | ConvertTo-Json) -Encoding UTF8

        $parameters = @{
            SnapshotFolder = $snapshotFolder
            ArtifactPrefix = 'Evaluation'
            RetentionCount = 1
            ProtectedExecutionIds = @('pending-execution')
        }
        $plan = Get-HPDCFSnapshotRetentionPlan @parameters

        $plan.TotalGroups | Should -Be 2
        $plan.RetainedGroups.Count | Should -Be 2
        $plan.RetainedGroups.PeriodId | Should -Contain '2025-W01'
        $plan.RetainedGroups.PeriodId | Should -Contain '2025-W02'
        $plan.ProtectedGroups.Count | Should -Be 1
        $plan.ProtectedGroups[0].ExecutionId | Should -Be 'pending-execution'
        $plan.ExpiredGroups.Count | Should -Be 0
    }

    It 'skips all cleanup when a pending handoff execution ID cannot be matched to a manifest' {
        $snapshotFolder = Join-Path $TestDrive 'UnresolvedProtectedSnapshots'
        New-Item -Path $snapshotFolder -ItemType Directory -Force | Out-Null

        foreach ($period in @('2025-W01', '2025-W02')) {
            $manifestPath = Join-Path $snapshotFolder "Evaluation-$period.manifest.json"
            Set-Content -LiteralPath $manifestPath -Value (@{
                Timestamp = '2025-01-01T10:00:00+00:00'
                ExecutionId = "execution-$period"
            } | ConvertTo-Json) -Encoding UTF8
        }

        $parameters = @{
            SnapshotFolder = $snapshotFolder
            ArtifactPrefix = 'Evaluation'
            RetentionCount = 1
            ProtectedExecutionIds = @('missing-pending-execution')
        }
        $plan = Get-HPDCFSnapshotRetentionPlan @parameters

        $plan.ExpiredGroups.Count | Should -Be 0
        $plan.RetainedGroups.Count | Should -Be 2
        $plan.UnresolvedProtectedExecutionIds | Should -Contain 'missing-pending-execution'
    }

    It 'retains failed-only periods and orders groups by recorded marker timestamps' {
        $snapshotFolder = Join-Path $TestDrive 'Snapshots'
        New-Item -Path $snapshotFolder -ItemType Directory -Force | Out-Null

        $oldFailedMarker = Join-Path $snapshotFolder 'Evaluation-2025-W01.failed'
        Set-Content -LiteralPath $oldFailedMarker -Value @(
            'Timestamp=2025-01-01T10:00:00+00:00'
            'Status=Failed'
        ) -Encoding ASCII

        $newFailedMarker = Join-Path $snapshotFolder 'Evaluation-2025-W02.failed'
        Set-Content -LiteralPath $newFailedMarker -Value @(
            'Timestamp=2025-02-01T10:00:00+00:00'
            'Status=Failed'
        ) -Encoding ASCII

        $plan = Get-HPDCFSnapshotRetentionPlan `
            -SnapshotFolder $snapshotFolder `
            -ArtifactPrefix 'Evaluation' `
            -RetentionCount 1

        $plan.TotalGroups | Should -Be 2
        $plan.RetainedGroups.Count | Should -Be 1
        $plan.RetainedGroups[0].PeriodId | Should -Be '2025-W02'
        $plan.ExpiredGroups.Count | Should -Be 1
        $plan.ExpiredGroups[0].PeriodId | Should -Be '2025-W01'
        $plan.ExpiredGroups[0].Files.Name | Should -Contain 'Evaluation-2025-W01.failed'
    }

    It 'uses manifest timestamps instead of mutable file modification times' {
        $snapshotFolder = Join-Path $TestDrive 'ManifestSnapshots'
        New-Item -Path $snapshotFolder -ItemType Directory -Force | Out-Null

        $olderManifest = Join-Path $snapshotFolder 'Evaluation-2025-W03.manifest.json'
        Set-Content -LiteralPath $olderManifest -Value (@{ Timestamp = '2025-03-01T10:00:00+00:00' } | ConvertTo-Json) -Encoding UTF8
        [System.IO.File]::SetLastWriteTimeUtc($olderManifest, [datetime]::SpecifyKind([datetime]::new(2026, 12, 1), [DateTimeKind]::Utc))

        $newerManifest = Join-Path $snapshotFolder 'Evaluation-2025-W04.manifest.json'
        Set-Content -LiteralPath $newerManifest -Value (@{ Timestamp = '2025-04-01T10:00:00+00:00' } | ConvertTo-Json) -Encoding UTF8
        [System.IO.File]::SetLastWriteTimeUtc($newerManifest, [datetime]::SpecifyKind([datetime]::new(2025, 1, 1), [DateTimeKind]::Utc))

        $plan = Get-HPDCFSnapshotRetentionPlan `
            -SnapshotFolder $snapshotFolder `
            -ArtifactPrefix 'Evaluation' `
            -RetentionCount 1

        $plan.RetainedGroups[0].PeriodId | Should -Be '2025-W04'
        $plan.ExpiredGroups[0].PeriodId | Should -Be '2025-W03'
    }
}
