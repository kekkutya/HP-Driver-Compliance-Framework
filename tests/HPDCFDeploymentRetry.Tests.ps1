BeforeAll {
    $stateManagementModulePath = Join-Path $PSScriptRoot '..\src\HP-DCF\SupportFiles\Automation\HPDCFStateManagement.psm1'
    Import-Module -Name $stateManagementModulePath -Force -ErrorAction Stop

    $global:HPDCFDeploymentLogEntries = @()
    function global:Write-ADTLogEntry {
        param(
            [Parameter(Mandatory)][string]$Message,
            [int]$Severity = 0
        )

        $global:HPDCFDeploymentLogEntries += [pscustomobject]@{
            Message = $Message
            Severity = $Severity
        }
    }

    $driverDeploymentPath = Join-Path $PSScriptRoot '..\src\HP-DCF\SupportFiles\DriverDeployment\Invoke-AppDeployToolkit.ps1'
    $tokens = $null
    $parseErrors = $null
    $driverDeploymentAst = [System.Management.Automation.Language.Parser]::ParseFile(
        $driverDeploymentPath,
        [ref]$tokens,
        [ref]$parseErrors
    )
    if ($parseErrors.Count -gt 0) {
        throw "Unable to parse DriverDeployment for retry-state tests: $($parseErrors[0].Message)"
    }

    $requiredFunctions = @(
        'Get-HPDCFDeploymentAttemptState',
        'Save-HPDCFDeploymentAttemptState',
        'Register-HPDCFDeploymentAttempt',
        'Set-HPDCFDeploymentAttemptResult'
    )
    $retryFunctionAsts = @(
        $driverDeploymentAst.FindAll(
            {
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $requiredFunctions -contains $node.Name
            },
            $true
        )
    )

    if ($retryFunctionAsts.Count -ne $requiredFunctions.Count) {
        throw "Expected [$($requiredFunctions.Count)] retry-state functions in DriverDeployment, found [$($retryFunctionAsts.Count)]."
    }

    foreach ($retryFunctionAst in $retryFunctionAsts) {
        . ([scriptblock]::Create($retryFunctionAst.Extent.Text))
    }
}

Describe 'DriverDeployment persistent retry state' {
    BeforeEach {
        $retryFolder = Join-Path $TestDrive 'Deployment'
        if (Test-Path -LiteralPath $retryFolder -PathType Container) {
            Remove-Item -LiteralPath $retryFolder -Recurse -Force
        }
        New-Item -Path $retryFolder -ItemType Directory -Force | Out-Null
        $global:HPDCFDeploymentRetryStateFile = Join-Path $retryFolder 'Deployment.retry.json'
        $global:HPDCFDeploymentRequestFile = Join-Path $retryFolder 'Deployment.request.json'
        $global:HPDCFMaximumDeploymentAttempts = 3
        $global:HPDCFDeploymentLogEntries = @()
    }

    It 'persists each HPIA start before returning the attempt record' {
        $request = @{
            SnapshotExecutionId = 'snapshot-a'
            Mode = 'Snapshot'
        }
        $request | ConvertTo-Json | Set-Content -LiteralPath $HPDCFDeploymentRequestFile -Encoding UTF8

        $firstAttempt = Register-HPDCFDeploymentAttempt
        $secondAttempt = Register-HPDCFDeploymentAttempt

        $firstAttempt.AttemptCount | Should -Be 1
        $secondAttempt.AttemptCount | Should -Be 2
        $state = Get-HPDCFDeploymentAttemptState
        $state.Valid | Should -Be $true
        $state.SnapshotExecutionId | Should -Be 'snapshot-a'
        $state.AttemptCount | Should -Be 2
        $state.Status | Should -Be 'InProgress'
    }

    It 'blocks a fourth automatic start and preserves the attempt count' {
        $request = @{
            SnapshotExecutionId = 'snapshot-a'
            Mode = 'Snapshot'
        }
        $request | ConvertTo-Json | Set-Content -LiteralPath $HPDCFDeploymentRequestFile -Encoding UTF8

        1..3 | ForEach-Object { Register-HPDCFDeploymentAttempt | Out-Null }

        { Register-HPDCFDeploymentAttempt } | Should -Throw '*RetryLimitReached*'
        (Get-HPDCFDeploymentAttemptState).AttemptCount | Should -Be 3
    }

    It 'starts a fresh counter for a new snapshot execution ID' {
        $request = @{
            SnapshotExecutionId = 'snapshot-a'
            Mode = 'Snapshot'
        }
        $request | ConvertTo-Json | Set-Content -LiteralPath $HPDCFDeploymentRequestFile -Encoding UTF8
        1..3 | ForEach-Object { Register-HPDCFDeploymentAttempt | Out-Null }

        $request.SnapshotExecutionId = 'snapshot-b'
        $request | ConvertTo-Json | Set-Content -LiteralPath $HPDCFDeploymentRequestFile -Encoding UTF8
        $newAttempt = Register-HPDCFDeploymentAttempt

        $newAttempt.SnapshotExecutionId | Should -Be 'snapshot-b'
        $newAttempt.AttemptCount | Should -Be 1
        (Get-HPDCFDeploymentAttemptState).AttemptCount | Should -Be 1
    }

    It 'allows an explicit ForceRun to override the automatic cap' {
        $request = @{
            SnapshotExecutionId = 'snapshot-a'
            Mode = 'Snapshot'
        }
        $request | ConvertTo-Json | Set-Content -LiteralPath $HPDCFDeploymentRequestFile -Encoding UTF8
        1..3 | ForEach-Object { Register-HPDCFDeploymentAttempt | Out-Null }

        $request.Mode = 'ForceRun'
        $request | ConvertTo-Json | Set-Content -LiteralPath $HPDCFDeploymentRequestFile -Encoding UTF8
        $overrideAttempt = Register-HPDCFDeploymentAttempt

        $overrideAttempt.AttemptCount | Should -Be 4
        (Get-HPDCFDeploymentAttemptState).AttemptCount | Should -Be 4
    }

    It 'fails closed on malformed state and lets an explicit ForceRun replace it' {
        $request = @{
            SnapshotExecutionId = 'snapshot-a'
            Mode = 'Snapshot'
        }
        $request | ConvertTo-Json | Set-Content -LiteralPath $HPDCFDeploymentRequestFile -Encoding UTF8
        Set-Content -LiteralPath $HPDCFDeploymentRetryStateFile -Value '{malformed' -Encoding UTF8

        { Register-HPDCFDeploymentAttempt } | Should -Throw '*RetryStateInvalid*'

        $request.Mode = 'ForceRun'
        $request | ConvertTo-Json | Set-Content -LiteralPath $HPDCFDeploymentRequestFile -Encoding UTF8
        $overrideAttempt = Register-HPDCFDeploymentAttempt

        $overrideAttempt.AttemptCount | Should -Be 1
        (Get-HPDCFDeploymentAttemptState).Valid | Should -Be $true
    }

    It 'fails closed on an out-of-range attempt count and lets an explicit ForceRun replace it' {
        $request = @{
            SnapshotExecutionId = 'snapshot-a'
            Mode = 'Snapshot'
        }
        $request | ConvertTo-Json | Set-Content -LiteralPath $HPDCFDeploymentRequestFile -Encoding UTF8
        @{
            SnapshotExecutionId = 'snapshot-a'
            AttemptCount = 1001
            Status = 'Completed'
        } | ConvertTo-Json | Set-Content -LiteralPath $HPDCFDeploymentRetryStateFile -Encoding UTF8

        { Register-HPDCFDeploymentAttempt } | Should -Throw '*RetryStateInvalid*'

        $request.Mode = 'ForceRun'
        $request | ConvertTo-Json | Set-Content -LiteralPath $HPDCFDeploymentRequestFile -Encoding UTF8
        $overrideAttempt = Register-HPDCFDeploymentAttempt

        $overrideAttempt.AttemptCount | Should -Be 1
        (Get-HPDCFDeploymentAttemptState).Valid | Should -Be $true
    }

    It 'records a completed HPIA result without clearing the snapshot count' {
        $request = @{
            SnapshotExecutionId = 'snapshot-a'
            Mode = 'Snapshot'
        }
        $request | ConvertTo-Json | Set-Content -LiteralPath $HPDCFDeploymentRequestFile -Encoding UTF8
        $attempt = Register-HPDCFDeploymentAttempt

        Set-HPDCFDeploymentAttemptResult `
            -AttemptState $attempt `
            -Status 'Completed' `
            -ExitCode 3020

        $state = Get-HPDCFDeploymentAttemptState
        $state.AttemptCount | Should -Be 1
        $state.Status | Should -Be 'Completed'
        (Get-Content -LiteralPath $HPDCFDeploymentRetryStateFile -Raw | ConvertFrom-Json).LastExitCode | Should -Be 3020
    }

    It 'records a timeout result with no exit code without clearing the snapshot count' {
        $request = @{
            SnapshotExecutionId = 'snapshot-a'
            Mode = 'Snapshot'
        }
        $request | ConvertTo-Json | Set-Content -LiteralPath $HPDCFDeploymentRequestFile -Encoding UTF8
        $attempt = Register-HPDCFDeploymentAttempt

        Set-HPDCFDeploymentAttemptResult `
            -AttemptState $attempt `
            -Status 'TimedOut' `
            -ExitCode $null

        $state = Get-Content -LiteralPath $HPDCFDeploymentRetryStateFile -Raw | ConvertFrom-Json
        $state.AttemptCount | Should -Be 1
        $state.Status | Should -Be 'TimedOut'
        [bool]$state.PSObject.Properties['LastExitCode'] | Should -Be $true
        $state.LastExitCode | Should -BeNullOrEmpty
    }
}
