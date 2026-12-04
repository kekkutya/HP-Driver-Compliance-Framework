<#
.SYNOPSIS
    HP Driver Compliance Framework - Scheduling Module

.DESCRIPTION
    Calculates DriverEvaluator schedule eligibility and occurrence identifiers
    from the supplied configuration and date. The calculation does not access
    the registry, system clock, network, or other external state.

.FUNCTIONS
    Get-DeltaScheduleState
        Returns the calculated schedule eligibility, period identifier, target
        date, reason, and schedule mode.

.INPUTS
    A hashtable containing the effective schedule configuration and an explicit
    DateTime value used as the calculation date.

.OUTPUTS
    A PSCustomObject describing the calculated schedule state.

.NOTES
    Registry configuration loading and schedule execution remain in
    DriverEvaluator.ps1.
#>

function Get-HPDCFISOWeek
{
    param
    (
        [Parameter(Mandatory)]
        [datetime]$Date
    )

    $DateOnly = $Date.Date

    $DaysFromMonday = (
        [int]$DateOnly.DayOfWeek +
        6
    ) % 7

    $WeekStart =
        $DateOnly.AddDays(-$DaysFromMonday)

    $WeekYear =
        $WeekStart.AddDays(3).Year

    $JanuaryFourth =
        [datetime]::new($WeekYear, 1, 4)

    $JanuaryFourthDaysFromMonday = (
        [int]$JanuaryFourth.DayOfWeek +
        6
    ) % 7

    $FirstISOWeekStart =
        $JanuaryFourth.AddDays(-$JanuaryFourthDaysFromMonday)

    $WeekNumber =
        [int](($WeekStart - $FirstISOWeekStart).TotalDays / 7) + 1

    return [PSCustomObject]@{
        WeekYear   = $WeekYear
        WeekNumber = $WeekNumber
    }
}


function Get-DeltaScheduleState
{
    param
    (
        [Parameter(Mandatory)]
        [hashtable]$Config,

        [Parameter(Mandatory)]
        [datetime]$Date
    )


    $Today =
        $Date.Date


    $ValidDays =
        [System.Enum]::GetNames(
            [System.DayOfWeek]
        )


    if ($Config.DayOfWeek -notin $ValidDays)
    {
        throw "Invalid DayOfWeek [$($Config.DayOfWeek)]."
    }


    $TargetDayOfWeek =
        [System.DayOfWeek]::$($Config.DayOfWeek)


    # --------------------------------------------------------
    # Monthly
    # --------------------------------------------------------

    if ($Config.ScheduleMode -eq "Monthly")
    {
        switch ($Config.MonthMode)
        {
            "All"
            {
                $MonthAllowed =
                    $true
            }

            "Even"
            {
                $MonthAllowed =
                    (($Today.Month % 2) -eq 0)
            }

            "Odd"
            {
                $MonthAllowed =
                    (($Today.Month % 2) -ne 0)
            }

            "Specific"
            {
                $ConfiguredMonths = @()

                if ($null -ne $Config.SpecificMonths)
                {
                    $ConfiguredMonths = @(
                        $Config.SpecificMonths |
                            Where-Object { $null -ne $_ }
                    )
                }

                if ($ConfiguredMonths.Count -eq 0)
                {
                    throw "SpecificMonths must contain at least one month when MonthMode is Specific."
                }

                $MonthAllowed =
                    ($Today.Month -in $ConfiguredMonths)
            }

            default
            {
                throw "Invalid MonthMode [$($Config.MonthMode)]."
            }
        }


        $BasePeriodId =
            $Today.ToString("yyyy-MM")


        if (-not $MonthAllowed)
        {
            return [PSCustomObject]@{
                Eligible     = $false
                PeriodId     = $BasePeriodId
                TargetDate   = $null
                Reason       = "Current month is excluded by schedule configuration."
                ScheduleMode = "Monthly"
            }
        }


        $FirstDayOfMonth = [datetime]::new(
            $Today.Year,
            $Today.Month,
            1,
            0,
            0,
            0,
            [System.DateTimeKind]::Local
        )


        $WeeksOfMonth = @($Config.WeeksOfMonth)
        if ($WeeksOfMonth.Count -eq 0)
        {
            throw "WeeksOfMonth must contain at least one value."
        }


        $Occurrences = @(
            foreach ($WeekOfMonth in $WeeksOfMonth)
            {
                if ($WeekOfMonth -notin @(-1,1,2,3,4,5))
                {
                    throw "WeeksOfMonth contains invalid value [$WeekOfMonth]. Valid values are 1-5 and -1 for Last."
                }

                if ($WeekOfMonth -eq -1)
                {
                    $LastDayOfMonth = $FirstDayOfMonth.AddMonths(1).AddDays(-1)
                    $DaysBack = (
                        [int]$LastDayOfMonth.DayOfWeek -
                        [int]$TargetDayOfWeek +
                        7
                    ) % 7
                    $OccurrenceDate = $LastDayOfMonth.AddDays(-$DaysBack).Date
                    $OccurrenceId = "WL"
                }
                else
                {
                    $DaysUntilTarget = (
                        [int]$TargetDayOfWeek -
                        [int]$FirstDayOfMonth.DayOfWeek +
                        7
                    ) % 7
                    $OccurrenceDate = $FirstDayOfMonth.AddDays(
                        $DaysUntilTarget + (($WeekOfMonth - 1) * 7)
                    ).Date
                    if ($OccurrenceDate.Month -ne $Today.Month)
                    {
                        continue
                    }
                    $OccurrenceId = "W$WeekOfMonth"
                }

                [PSCustomObject]@{
                    Week       = $WeekOfMonth
                    Id         = $OccurrenceId
                    TargetDate = $OccurrenceDate
                }
            }
        ) | Sort-Object TargetDate


        if ($Occurrences.Count -eq 0)
        {
            return [PSCustomObject]@{
                Eligible     = $false
                PeriodId     = $BasePeriodId
                TargetDate   = $null
                Reason       = "Configured weekday occurrence does not exist in this month."
                ScheduleMode = "Monthly"
            }
        }


        if ($Config.RunOnOrAfter)
        {
            # Catch-up semantics: use the latest configured occurrence already reached.
            # Once a later occurrence is reached, an older missed occurrence is obsolete.
            $SelectedOccurrence = @(
                $Occurrences | Where-Object { $_.TargetDate -le $Today }
            ) | Select-Object -Last 1

            $Eligible = ($null -ne $SelectedOccurrence)
        }
        else
        {
            # Exact-day semantics: a missed occurrence is not caught up later.
            $SelectedOccurrence = @(
                $Occurrences | Where-Object { $_.TargetDate -eq $Today }
            ) | Select-Object -First 1

            $Eligible = ($null -ne $SelectedOccurrence)
        }


        if ($null -ne $SelectedOccurrence)
        {
            $PeriodId = "$BasePeriodId-$($SelectedOccurrence.Id)"
            $TargetDate = $SelectedOccurrence.TargetDate
        }
        else
        {
            $PeriodId = $BasePeriodId
            $TargetDate = ($Occurrences | Select-Object -First 1).TargetDate
        }


        return [PSCustomObject]@{
            Eligible     = $Eligible
            PeriodId     = $PeriodId
            TargetDate   = $TargetDate
            Reason       = $(if ($Eligible) {
                "Monthly schedule is eligible for occurrence [$($SelectedOccurrence.Id)]."
            } else {
                "No configured monthly occurrence is eligible today."
            })
            ScheduleMode = "Monthly"
        }
    }


    # --------------------------------------------------------
    # Weekly
    # --------------------------------------------------------

    if ($Config.ScheduleMode -eq "Weekly")
    {
        $ISOWeek =
            Get-HPDCFISOWeek -Date $Today

        $WeekNumber =
            $ISOWeek.WeekNumber


        switch ($Config.WeekParity)
        {
            "All"
            {
                $WeekAllowed =
                    $true
            }

            "Even"
            {
                $WeekAllowed =
                    (($WeekNumber % 2) -eq 0)
            }

            "Odd"
            {
                $WeekAllowed =
                    (($WeekNumber % 2) -ne 0)
            }

            default
            {
                throw "Invalid WeekParity [$($Config.WeekParity)]."
            }
        }


        $DaysSinceMonday = (
            [int]$Today.DayOfWeek -
            [int][System.DayOfWeek]::Monday +
            7
        ) % 7


        $WeekStart =
            $Today.AddDays(
                -$DaysSinceMonday
            )

        $WeekYear =
            $ISOWeek.WeekYear

        $PeriodId =
            "{0}-W{1:D2}" -f
                $WeekYear,
                $WeekNumber


        $TargetOffset = (
            [int]$TargetDayOfWeek -
            [int][System.DayOfWeek]::Monday +
            7
        ) % 7


        $TargetDate =
            $WeekStart.AddDays(
                $TargetOffset
            ).Date


        if (-not $WeekAllowed)
        {
            return [PSCustomObject]@{
                Eligible     = $false
                PeriodId     = $PeriodId
                TargetDate   = $TargetDate
                Reason       = "Current week is excluded by WeekParity configuration."
                ScheduleMode = "Weekly"
            }
        }


        if ($Config.RunOnOrAfter)
        {
            $Eligible =
                ($Today -ge $TargetDate)
        }
        else
        {
            $Eligible =
                ($Today -eq $TargetDate)
        }


        return [PSCustomObject]@{
            Eligible =
                $Eligible

            PeriodId =
                $PeriodId

            TargetDate =
                $TargetDate

            Reason =
                $(if ($Eligible)
                {
                    "Weekly schedule is eligible."
                }
                else
                {
                    "Scheduled weekday has not been reached."
                })

            ScheduleMode =
                "Weekly"
        }
    }


    throw "Invalid ScheduleMode [$($Config.ScheduleMode)]."
}

Export-ModuleMember -Function 'Get-DeltaScheduleState'
