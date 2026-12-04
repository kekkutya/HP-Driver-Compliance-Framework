<#
.SYNOPSIS
    HP Driver Compliance Framework - Shared Configuration Module

.DESCRIPTION
    Provides deterministic parsing and normalization for framework configuration
    values shared by HP-DCF automation components.

.FUNCTIONS
    ConvertTo-HPDCFExcludedSoftPaqs
        Parses and normalizes a comma-separated SoftPaq exclusion list.

    Get-HPDCFDeployableSoftPaqs
        Normalizes SoftPaq IDs and filters a frozen list using the current exclusions.

.INPUTS
    Configuration values are supplied directly by the calling component.

.OUTPUTS
    Normalized configuration values and filtered SoftPaq ID arrays.

.NOTES
    This module does not read the registry, write logs, or control execution.
    Callers remain responsible for configuration retrieval and error handling.
#>

function ConvertTo-HPDCFNormalizedSoftPaqId
{
    param
    (
        [AllowNull()]
        [string]$Value
    )

    if ($null -eq $Value)
    {
        return ''
    }

    return ($Value.Trim() -replace '^(?i)sp', '')
}

function ConvertTo-HPDCFExcludedSoftPaqs
{
    [CmdletBinding()]
    param
    (
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Value,

        [AllowNull()]
        [string[]]$DefaultValue = @()
    )

    if ([string]::IsNullOrWhiteSpace($Value))
    {
        return @($DefaultValue)
    }

    return @(
        $Value -split ',' |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
            ForEach-Object {
                $OriginalSoftPaq = $_
                $NormalizedSoftPaq = ConvertTo-HPDCFNormalizedSoftPaqId -Value $OriginalSoftPaq

                if ($NormalizedSoftPaq -notmatch '^\d+$')
                {
                    throw "Invalid ExcludeSoftPaqs entry [$OriginalSoftPaq]. Use comma-separated SoftPaq numbers, e.g. 123456,234567."
                }

                $NormalizedSoftPaq
            } |
            Select-Object -Unique
    )
}

function Get-HPDCFDeployableSoftPaqs
{
    [CmdletBinding()]
    param
    (
        [AllowEmptyCollection()]
        [string[]]$SoftPaqs = @(),

        [AllowEmptyCollection()]
        [string[]]$ExcludedSoftPaqs = @()
    )

    $NormalizedExclusions = @(
        $ExcludedSoftPaqs |
            ForEach-Object { ConvertTo-HPDCFNormalizedSoftPaqId -Value ([string]$_) } |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )

    return @(
        $SoftPaqs |
            ForEach-Object { ConvertTo-HPDCFNormalizedSoftPaqId -Value ([string]$_) } |
            Where-Object {
                -not [string]::IsNullOrWhiteSpace($_) -and
                $_ -notin $NormalizedExclusions
            }
    )
}

Export-ModuleMember -Function @(
    'ConvertTo-HPDCFExcludedSoftPaqs',
    'Get-HPDCFDeployableSoftPaqs'
)
