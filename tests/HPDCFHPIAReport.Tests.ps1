BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\src\HP-DCF\SupportFiles\Automation\HPIALifecycle.psm1'
    Import-Module -Name $modulePath -Force -ErrorAction Stop

    function Write-TestHPIAReport {
        param
        (
            [Parameter(Mandatory)]
            [string]$Path,

            [Parameter(Mandatory)]
            [string]$LastAnalyzedDate,

            [switch]$AddPadding
        )

        $HPIA = @{
            LastAnalyzedDate = $LastAnalyzedDate
            ExitCode         = 0
        }

        if ($AddPadding)
        {
            $HPIA.Padding = 'additional report content'
        }

        @{ HPIA = $HPIA } |
            ConvertTo-Json -Depth 4 |
            Set-Content -LiteralPath $Path -Encoding UTF8
    }
}

Describe 'HPIA JSON report selection' {
    BeforeEach {
        $script:ReportFolder = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        New-Item -Path $script:ReportFolder -ItemType Directory -Force | Out-Null
    }

    It 'captures existing report state and selects the newest changed valid report' {
        $existingReport = Join-Path $ReportFolder 'existing.json'
        Write-TestHPIAReport `
            -Path $existingReport `
            -LastAnalyzedDate '2026-01-01T00:00:00+00:00'

        $reportsBefore = Get-HPDCFHPIAJsonReportState -ReportFolder $ReportFolder
        $reportsBefore.ContainsKey($existingReport) | Should -BeTrue

        Write-TestHPIAReport `
            -Path (Join-Path $ReportFolder 'older-new.json') `
            -LastAnalyzedDate '2026-11-30T00:00:00+00:00'

        Write-TestHPIAReport `
            -Path (Join-Path $ReportFolder 'newest-new.json') `
            -LastAnalyzedDate '2026-12-02T00:00:00+00:00'

        $selected = Find-HPDCFLatestHPIAReport `
            -ReportFolder $ReportFolder `
            -ReportsBefore $reportsBefore

        $selected.File.Name | Should -Be 'newest-new.json'
        $selected.AnalyzedAt | Should -Be ([DateTimeOffset]'2026-12-02T00:00:00+00:00')
    }

    It 'recognizes a modified report using its captured timestamp and length' {
        $reportPath = Join-Path $ReportFolder 'modified.json'
        Write-TestHPIAReport `
            -Path $reportPath `
            -LastAnalyzedDate '2026-01-01T00:00:00+00:00'

        $reportsBefore = Get-HPDCFHPIAJsonReportState -ReportFolder $ReportFolder

        Write-TestHPIAReport `
            -Path $reportPath `
            -LastAnalyzedDate '2026-12-01T00:00:00+00:00' `
            -AddPadding

        $selected = Find-HPDCFLatestHPIAReport `
            -ReportFolder $ReportFolder `
            -ReportsBefore $reportsBefore

        $selected.File.Name | Should -Be 'modified.json'
        $selected.AnalyzedAt | Should -Be ([DateTimeOffset]'2026-12-01T00:00:00+00:00')
    }

    It 'ignores unchanged reports' {
        Write-TestHPIAReport `
            -Path (Join-Path $ReportFolder 'unchanged.json') `
            -LastAnalyzedDate '2026-12-02T00:00:00+00:00'

        $reportsBefore = Get-HPDCFHPIAJsonReportState -ReportFolder $ReportFolder

        $selected = Find-HPDCFLatestHPIAReport `
            -ReportFolder $ReportFolder `
            -ReportsBefore $reportsBefore

        $selected | Should -Be $null
    }

    It 'skips malformed changed reports and logs a warning through the supplied action' {
        $reportPath = Join-Path $ReportFolder 'malformed.json'
        Set-Content -LiteralPath $reportPath -Value '{ invalid json' -Encoding UTF8
        $reportsBefore = @{}
        $global:HPDCFReportTestLogEntries = @()
        $logAction = {
            param($Message, $Level)
            $global:HPDCFReportTestLogEntries += [PSCustomObject]@{
                Message = $Message
                Level = $Level
            }
        }

        $selected = Find-HPDCFLatestHPIAReport `
            -ReportFolder $ReportFolder `
            -ReportsBefore $reportsBefore `
            -LogAction $logAction

        $selected | Should -Be $null
        $global:HPDCFReportTestLogEntries.Count | Should -Be 1
        $global:HPDCFReportTestLogEntries[0].Level | Should -Be 'WARNING'
        $global:HPDCFReportTestLogEntries[0].Message | Should -Match 'malformed\.json'
    }

    It 'returns no report when changed JSON has no HPIA analysis timestamp' {
        @{ Other = @{ Value = 1 } } |
            ConvertTo-Json -Depth 4 |
            Set-Content -LiteralPath (Join-Path $ReportFolder 'missing-analysis.json') -Encoding UTF8

        $selected = Find-HPDCFLatestHPIAReport `
            -ReportFolder $ReportFolder `
            -ReportsBefore @{}

        $selected | Should -Be $null
    }
}
