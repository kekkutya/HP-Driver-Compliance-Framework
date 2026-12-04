BeforeAll {
    $script:PsadtManifestPath = Join-Path $PSScriptRoot '..\src\HP-DCF\SupportFiles\DriverDeployment\PSAppDeployToolkit\PSAppDeployToolkit.psd1'
    $script:DriverDeploymentScriptPath = Join-Path $PSScriptRoot '..\src\HP-DCF\SupportFiles\DriverDeployment\Invoke-AppDeployToolkit.ps1'

    Import-Module -Name $script:PsadtManifestPath -Force -ErrorAction Stop

    $script:StartADTProcessCommand = Get-Command -Name 'Start-ADTProcess' -Module 'PSAppDeployToolkit' -ErrorAction Stop
}

Describe 'DriverDeployment PSADT asynchronous process start' {
    It 'uses a supported PSADT parameter set for the HPIA launch' {
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:DriverDeploymentScriptPath, [ref]$tokens, [ref]$parseErrors)

        $parseErrors | Should -BeNullOrEmpty

        $startCommands = @(
            $ast.FindAll(
                {
                    param($node)
                    $node -is [System.Management.Automation.Language.CommandAst] -and
                    $node.GetCommandName() -eq 'Start-ADTProcess'
                },
                $true
            )
        )

        $asyncCommands = @(
            $startCommands | Where-Object {
                $parameterNames = @(
                    $_.CommandElements |
                        Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } |
                        ForEach-Object { $_.ParameterName }
                )
                $parameterNames -contains 'NoWait'
            }
        )

        $asyncCommands.Count | Should -Be 1

        $asyncParameterNames = @(
            $asyncCommands[0].CommandElements |
                Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } |
                ForEach-Object { $_.ParameterName }
        )

        foreach ($requiredName in @('FilePath', 'ArgumentList', 'WaitForChildProcesses', 'NoWait', 'PassThru')) {
            $asyncParameterNames | Should -Contain $requiredName
        }

        $asyncParameterNames | Should -Not -Contain 'SuccessExitCodes'
        $asyncParameterNames | Should -Not -Contain 'RebootExitCodes'

        $requiredParameterNames = @('FilePath', 'ArgumentList', 'WaitForChildProcesses', 'NoWait', 'PassThru')
        $compatibleParameterSetFound = $false

        foreach ($parameterSet in $script:StartADTProcessCommand.ParameterSets) {
            $setParameterNames = @(
                $parameterSet.Parameters |
                    ForEach-Object { $_.Name }
            )
            $missingParameterNames = @(
                $requiredParameterNames |
                    Where-Object { $setParameterNames -notcontains $_ }
            )

            if ($missingParameterNames.Count -eq 0) {
                $compatibleParameterSetFound = $true
                break
            }
        }

        $compatibleParameterSetFound | Should -BeTrue
    }

    It 'returns HPIA success, reboot, and handled failure exit codes through the async task' {
        $childScriptPath = Join-Path $TestDrive 'HPIAExitCode.ps1'
        Set-Content -LiteralPath $childScriptPath -Value 'exit [int]$env:HPDCF_TEST_EXIT_CODE' -Encoding ASCII -ErrorAction Stop

        $hostPath = (Get-Process -Id $PID).Path
        $previousExitCode = [Environment]::GetEnvironmentVariable('HPDCF_TEST_EXIT_CODE', [EnvironmentVariableTarget]::Process)
        $execution = $null

        try {
            foreach ($expectedExitCode in @(0, 256, 1641, 3010, 3020, 4098, 4099)) {
                $env:HPDCF_TEST_EXIT_CODE = [string]$expectedExitCode
                $argumentList = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}"' -f $childScriptPath

                $execution = Start-ADTProcess -FilePath $hostPath -ArgumentList $argumentList -WaitForChildProcesses -NoWait -PassThru -ErrorAction Stop

                $execution.Process | Should -BeOfType ([System.Diagnostics.Process])
                $execution.Task.Wait([TimeSpan]::FromSeconds(20)) | Should -BeTrue

                $result = $execution.Task.GetAwaiter().GetResult()
                $result.ExitCode | Should -Be $expectedExitCode

                $execution.Process.Dispose()
                $execution = $null
            }
        }
        finally {
            if ($null -ne $execution -and $execution.Process -is [System.Diagnostics.Process]) {
                $execution.Process.Dispose()
            }

            if ($null -eq $previousExitCode) {
                Remove-Item Env:\HPDCF_TEST_EXIT_CODE -ErrorAction SilentlyContinue
            }
            else {
                $env:HPDCF_TEST_EXIT_CODE = $previousExitCode
            }
        }
    }
}
