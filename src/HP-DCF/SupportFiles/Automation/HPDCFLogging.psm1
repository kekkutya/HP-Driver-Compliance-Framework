<#
.SYNOPSIS
    HP Driver Compliance Framework - Shared Logging Module

.DESCRIPTION
    Provides common log-file initialization and timestamped entry formatting for
    HP-DCF automation scripts. Each caller supplies its own log-file path, so
    component logs remain separate.

    Existing log files receive two blank lines before a new execution block.
    Log entries use the shared timestamp, severity, and UTF-8 format.

.FUNCTIONS
    Initialize-HPDCFLog
        Creates the log directory and separates a new execution block.

    Write-HPDCFLog
        Appends a timestamped log entry with a validated severity level.

.INPUTS
    Function parameters are supplied directly by the calling automation script.

.OUTPUTS
    No success output is written to the pipeline.

.NOTES
    The module provides formatting and file operations only. It does not combine
    the DriverEvaluator and DriverDeployer log files.
#>

function Initialize-HPDCFLog
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Path
    )

    $LogDirectory = Split-Path -Path $Path -Parent

    if (-not [string]::IsNullOrWhiteSpace($LogDirectory) -and
        -not (Test-Path -LiteralPath $LogDirectory -PathType Container))
    {
        New-Item -Path $LogDirectory -ItemType Directory -Force -ErrorAction Stop |
            Out-Null
    }

    if (Test-Path -LiteralPath $Path -PathType Leaf)
    {
        Add-Content -LiteralPath $Path -Value '' -Encoding UTF8 -ErrorAction Stop
        Add-Content -LiteralPath $Path -Value '' -Encoding UTF8 -ErrorAction Stop
    }
}

function Write-HPDCFLog
{
    [CmdletBinding()]
    param
    (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Path,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Message,

        [ValidateSet('INFO', 'WARNING', 'ERROR')]
        [string]$Level = 'INFO'
    )

    $LogDirectory = Split-Path -Path $Path -Parent

    if (-not [string]::IsNullOrWhiteSpace($LogDirectory) -and
        -not (Test-Path -LiteralPath $LogDirectory -PathType Container))
    {
        New-Item -Path $LogDirectory -ItemType Directory -Force -ErrorAction Stop |
            Out-Null
    }

    $Timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'
    $LogEntry = '[{0}] [{1}] {2}' -f $Timestamp, $Level, $Message

    Add-Content -LiteralPath $Path -Value $LogEntry -Encoding UTF8 -ErrorAction Stop
}

Export-ModuleMember -Function @(
    'Initialize-HPDCFLog',
    'Write-HPDCFLog'
)
