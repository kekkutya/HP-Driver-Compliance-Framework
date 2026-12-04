BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\src\HP-DCF\SupportFiles\Automation\HPDCFScheduling.psm1'
    Import-Module -Name $modulePath -Force -ErrorAction Stop

    function New-DefaultScheduleConfig
    {
        @{
            ScheduleMode   = 'Monthly'
            MonthMode      = 'All'
            SpecificMonths = @()
            WeeksOfMonth   = @(3)
            WeekParity     = 'All'
            DayOfWeek      = 'Wednesday'
            RunOnOrAfter   = $false
        }
    }

    function Invoke-Schedule
    {
        param
        (
            [hashtable]$Config,
            [datetime]$Date
        )

        Get-DeltaScheduleState -Config $Config -Date $Date
    }
}

Describe 'Get-DeltaScheduleState' {
    Context 'Monthly schedules' {
        It 'marks the configured third weekday as eligible on the exact date' {
            $config = New-DefaultScheduleConfig
            $result = Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 16))

            $result.Eligible | Should -Be $true
            $result.PeriodId | Should -Be '2026-12-W3'
            $result.TargetDate.ToString('yyyy-MM-dd') | Should -Be '2026-12-16'
            $result.ScheduleMode | Should -Be 'Monthly'
        }

        It 'does not catch up a missed occurrence when RunOnOrAfter is disabled' {
            $config = New-DefaultScheduleConfig
            $result = Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 17))

            $result.Eligible | Should -Be $false
            $result.PeriodId | Should -Be '2026-12'
            $result.TargetDate.ToString('yyyy-MM-dd') | Should -Be '2026-12-16'
        }

        It 'selects the latest reached occurrence when catch-up is enabled' {
            $config = New-DefaultScheduleConfig
            $config.WeeksOfMonth = @(1, 3)
            $config.RunOnOrAfter = $true
            $result = Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 24))

            $result.Eligible | Should -Be $true
            $result.PeriodId | Should -Be '2026-12-W3'
            $result.TargetDate.ToString('yyyy-MM-dd') | Should -Be '2026-12-16'
        }

        It 'remains ineligible before the first configured occurrence during catch-up' {
            $config = New-DefaultScheduleConfig
            $config.WeeksOfMonth = @(1, 3)
            $config.RunOnOrAfter = $true
            $result = Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 1))

            $result.Eligible | Should -Be $false
            $result.PeriodId | Should -Be '2026-12'
            $result.TargetDate.ToString('yyyy-MM-dd') | Should -Be '2026-12-02'
        }

        It 'excludes months outside SpecificMonths' {
            $config = New-DefaultScheduleConfig
            $config.MonthMode = 'Specific'
            $config.SpecificMonths = @(1, 2)
            $result = Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 16))

            $result.Eligible | Should -Be $false
            $result.PeriodId | Should -Be '2026-12'
            $result.TargetDate | Should -Be $null
        }

        It 'applies even and odd month selection' {
            $evenConfig = New-DefaultScheduleConfig
            $evenConfig.MonthMode = 'Even'
            $evenResult = Invoke-Schedule -Config $evenConfig -Date ([datetime]::new(2026, 6, 17))

            $oddConfig = New-DefaultScheduleConfig
            $oddConfig.MonthMode = 'Odd'
            $oddResult = Invoke-Schedule -Config $oddConfig -Date ([datetime]::new(2026, 6, 17))

            $evenResult.Eligible | Should -Be $true
            $oddResult.Eligible | Should -Be $false
        }

        It 'supports the last weekday occurrence in a month' {
            $config = New-DefaultScheduleConfig
            $config.WeeksOfMonth = @(-1)
            $config.DayOfWeek = 'Monday'
            $result = Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 11, 30))

            $result.Eligible | Should -Be $true
            $result.PeriodId | Should -Be '2026-11-WL'
            $result.TargetDate.ToString('yyyy-MM-dd') | Should -Be '2026-11-30'
        }

        It 'returns no target date when a configured fifth weekday does not exist' {
            $config = New-DefaultScheduleConfig
            $config.WeeksOfMonth = @(5)
            $config.DayOfWeek = 'Monday'
            $result = Invoke-Schedule -Config $config -Date ([datetime]::new(2021, 2, 1))

            $result.Eligible | Should -Be $false
            $result.PeriodId | Should -Be '2021-02'
            $result.TargetDate | Should -Be $null
        }
    }

    Context 'Weekly schedules' {
        It 'uses the configured weekday and a Monday-based week number' {
            $config = New-DefaultScheduleConfig
            $config.ScheduleMode = 'Weekly'
            $result = Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 16))

            $result.Eligible | Should -Be $true
            $result.PeriodId | Should -Be '2026-W51'
            $result.TargetDate.ToString('yyyy-MM-dd') | Should -Be '2026-12-16'
            $result.ScheduleMode | Should -Be 'Weekly'
        }

        It 'does not catch up a missed occurrence when RunOnOrAfter is disabled' {
            $config = New-DefaultScheduleConfig
            $config.ScheduleMode = 'Weekly'
            $result = Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 17))

            $result.Eligible | Should -Be $false
            $result.TargetDate.ToString('yyyy-MM-dd') | Should -Be '2026-12-16'
        }

        It 'allows a missed weekly occurrence when RunOnOrAfter is enabled' {
            $config = New-DefaultScheduleConfig
            $config.ScheduleMode = 'Weekly'
            $config.RunOnOrAfter = $true
            $result = Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 17))

            $result.Eligible | Should -Be $true
            $result.TargetDate.ToString('yyyy-MM-dd') | Should -Be '2026-12-16'
        }

        It 'applies even and odd week parity' {
            $evenConfig = New-DefaultScheduleConfig
            $evenConfig.ScheduleMode = 'Weekly'
            $evenConfig.WeekParity = 'Even'
            $evenResult = Invoke-Schedule -Config $evenConfig -Date ([datetime]::new(2026, 12, 16))

            $oddConfig = New-DefaultScheduleConfig
            $oddConfig.ScheduleMode = 'Weekly'
            $oddConfig.WeekParity = 'Odd'
            $oddResult = Invoke-Schedule -Config $oddConfig -Date ([datetime]::new(2026, 12, 16))

            $evenResult.Eligible | Should -Be $false
            $oddResult.Eligible | Should -Be $true
        }

        It 'uses the ISO week-year to keep the first and last week IDs distinct' {
            $config = New-DefaultScheduleConfig
            $config.ScheduleMode = 'Weekly'
            $januaryResult = Invoke-Schedule -Config $config -Date ([datetime]::new(2025, 1, 1))
            $decemberResult = Invoke-Schedule -Config $config -Date ([datetime]::new(2025, 12, 31))
            $week53Result = Invoke-Schedule -Config $config -Date ([datetime]::new(2020, 12, 31))
            $january2021Result = Invoke-Schedule -Config $config -Date ([datetime]::new(2021, 1, 1))
            $december2019Result = Invoke-Schedule -Config $config -Date ([datetime]::new(2019, 12, 30))

            $januaryResult.PeriodId | Should -Be '2025-W01'
            $decemberResult.PeriodId | Should -Be '2026-W01'
            $januaryResult.PeriodId | Should -Not -Be $decemberResult.PeriodId
            $week53Result.PeriodId | Should -Be '2020-W53'
            $january2021Result.PeriodId | Should -Be '2020-W53'
            $december2019Result.PeriodId | Should -Be '2020-W01'
        }
    }

    Context 'Configuration validation' {
        It 'requires the caller to provide the calculation date' {
            $dateParameter = (Get-Command Get-DeltaScheduleState).Parameters['Date']
            $parameterAttribute = $dateParameter.Attributes | Where-Object {
                $_ -is [System.Management.Automation.ParameterAttribute]
            }

            $parameterAttribute.Mandatory | Should -Be $true
        }

        It 'rejects an invalid day of week' {
            $config = New-DefaultScheduleConfig
            $config.DayOfWeek = 'Funday'

            { Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 16)) } | Should -Throw
        }

        It 'rejects an invalid month mode' {
            $config = New-DefaultScheduleConfig
            $config.MonthMode = 'Quarterly'

            { Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 16)) } | Should -Throw
        }

        It 'rejects Specific month mode when no months are configured' {
            $config = New-DefaultScheduleConfig
            $config.MonthMode = 'Specific'
            $config.SpecificMonths = @()

            { Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 16)) } |
                Should -Throw '*SpecificMonths must contain at least one month*'
        }

        It 'rejects an invalid monthly occurrence number' {
            $config = New-DefaultScheduleConfig
            $config.WeeksOfMonth = @(0)

            { Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 16)) } | Should -Throw
        }

        It 'rejects an invalid week parity' {
            $config = New-DefaultScheduleConfig
            $config.ScheduleMode = 'Weekly'
            $config.WeekParity = 'Alternate'

            { Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 16)) } | Should -Throw
        }

        It 'rejects an invalid schedule mode' {
            $config = New-DefaultScheduleConfig
            $config.ScheduleMode = 'Daily'

            { Invoke-Schedule -Config $config -Date ([datetime]::new(2026, 12, 16)) } | Should -Throw
        }
    }
}
