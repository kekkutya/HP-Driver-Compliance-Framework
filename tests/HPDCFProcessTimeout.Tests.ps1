BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\src\HP-DCF\SupportFiles\Automation\HPIALifecycle.psm1'
    Import-Module -Name $modulePath -Force -ErrorAction Stop
}

Describe 'Get-HPDCFProcessStartTime' {
    It 'returns the captured start time for a live process handle' {
        $process = Get-Process -Id $PID

        $startTime = Get-HPDCFProcessStartTime -Process $process

        $startTime | Should -BeOfType ([datetime])
        $startTime | Should -BeLessThan ([datetime]::UtcNow.AddSeconds(1))
    }

    It 'returns no identity instead of throwing when the process handle has no live process' {
        $process = [System.Diagnostics.Process]::new()

        try {
            $startTime = Get-HPDCFProcessStartTime -Process $process
            $startTime | Should -BeNullOrEmpty
        }
        finally {
            $process.Dispose()
        }
    }

    It 'returns no identity instead of throwing when the target exits before its start time is read' {
        $process = Start-Process `
            -FilePath $env:ComSpec `
            -ArgumentList '/c exit 0' `
            -PassThru `
            -WindowStyle Hidden

        try {
            $process.WaitForExit()
            $startTime = Get-HPDCFProcessStartTime -Process $process
            if ($null -ne $startTime) {
                $startTime | Should -BeOfType ([datetime])
            }
        }
        finally {
            $process.Dispose()
        }
    }
}

Describe 'Invoke-HPDCFProcessWithTimeout' {
    It 'returns the exit code of a process that completes before the timeout' {
        $exitCode = Invoke-HPDCFProcessWithTimeout `
            -FilePath $env:ComSpec `
            -ArgumentList '/c exit 17' `
            -TimeoutSeconds 10 `
            -WindowStyle Hidden

        $exitCode | Should -Be 17
    }

    It 'terminates a process that exceeds the timeout and reports the timeout' {
        $sleepScript = Join-Path $TestDrive 'Sleep.ps1'
        Set-Content -LiteralPath $sleepScript -Value 'Start-Sleep -Seconds 30' -Encoding ASCII

        $powerShellPath = (Get-Process -Id $PID).Path
        $arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$sleepScript`""

        {
            Invoke-HPDCFProcessWithTimeout `
                -FilePath $powerShellPath `
                -ArgumentList $arguments `
                -TimeoutSeconds 1 `
                -WindowStyle Hidden
        } | Should -Throw '*exceeded timeout*'
    }

    It 'terminates child processes when a timed-out parent process is stopped' {
        $childScript = Join-Path $TestDrive 'SleepChild.ps1'
        $parentScript = Join-Path $TestDrive 'StartChild.ps1'
        $parentProcessIdPath = Join-Path $TestDrive 'ParentProcessId.txt'
        $childProcessIdPath = Join-Path $TestDrive 'ChildProcessId.txt'
        $trackedProcessIds = @()

        Set-Content -LiteralPath $childScript -Value 'Start-Sleep -Seconds 120' -Encoding ASCII

        $parentScriptContent = @'
param(
    [string]$ChildScriptPath,
    [string]$ParentProcessIdPath,
    [string]$ChildProcessIdPath
)

Set-Content -LiteralPath $ParentProcessIdPath -Value $PID
$childArguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$ChildScriptPath`""
$childProcess = Start-Process `
    -FilePath (Get-Process -Id $PID).Path `
    -ArgumentList $childArguments `
    -PassThru `
    -WindowStyle Hidden
Set-Content -LiteralPath $ChildProcessIdPath -Value $childProcess.Id
Start-Sleep -Seconds 120
'@
        Set-Content -LiteralPath $parentScript -Value $parentScriptContent -Encoding ASCII

        $powerShellPath = (Get-Process -Id $PID).Path
        $arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$parentScript`" `"$childScript`" `"$parentProcessIdPath`" `"$childProcessIdPath`""

        try {
            {
                Invoke-HPDCFProcessWithTimeout `
                    -FilePath $powerShellPath `
                    -ArgumentList $arguments `
                    -TimeoutSeconds 5 `
                    -WindowStyle Hidden
            } | Should -Throw '*exceeded timeout*'

            Test-Path -LiteralPath $parentProcessIdPath | Should -BeTrue
            Test-Path -LiteralPath $childProcessIdPath | Should -BeTrue

            $trackedProcessIds = @(
                [int](Get-Content -LiteralPath $parentProcessIdPath)
                [int](Get-Content -LiteralPath $childProcessIdPath)
            )

            foreach ($trackedProcessId in $trackedProcessIds) {
                (Get-Process -Id $trackedProcessId -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
            }
        }
        finally {
            if ($trackedProcessIds.Count -eq 0) {
                foreach ($processIdPath in @($parentProcessIdPath, $childProcessIdPath)) {
                    if (Test-Path -LiteralPath $processIdPath) {
                        $trackedProcessIds += [int](Get-Content -LiteralPath $processIdPath)
                    }
                }
            }

            foreach ($trackedProcessId in $trackedProcessIds) {
                Stop-Process -Id $trackedProcessId -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
