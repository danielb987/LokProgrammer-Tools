<#
.SYNOPSIS
    Lists the differences between two CV files.

.DESCRIPTION
    Compares two files as Backup-DccCv.ps1 writes them; no LokProgrammer is needed. One row for each CV whose values differ, that is in only one file, or that is unconfirmed in either.

.PARAMETER Reference
    The first file.

.PARAMETER Difference
    The second file.

.OUTPUTS
    Page, CV, Reference, Difference and Confirmed. A value is empty where its file has no such CV; Confirmed is False if either value is unconfirmed.

.EXAMPLE
    ./Compare-DccCv.ps1 -Reference before.csv -Difference after.csv | Format-Table
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Reference,
    [Parameter(Mandatory)] [string] $Difference
)

$ErrorActionPreference = 'Stop'

. $PSScriptRoot/DccCvHelpers.ps1

$old = @{}
$new = @{}

foreach ($row in Import-DccCvFile $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Reference)) {
    $old[(Get-DccCvKey $row)] = $row
}

foreach ($row in Import-DccCvFile $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Difference)) {
    $new[(Get-DccCvKey $row)] = $row
}

$rows = @($old.Values) + @($new.Values | Where-Object { -not $old.ContainsKey((Get-DccCvKey $_)) })

foreach ($row in $rows | Sort-Object CV31, CV32, CV) {
    $key = Get-DccCvKey $row
    $first = $old[$key]
    $second = $new[$key]

    if (-not $first -or -not $second -or $first.Value -ne $second.Value -or -not $first.Confirmed -or -not $second.Confirmed) {
        [pscustomobject] @{
            Page       = if ($null -ne $row.CV31) { '{0}/{1}' -f $row.CV31, $row.CV32 } else { '' }
            CV         = $row.CV
            Reference  = $first.Value
            Difference = $second.Value
            Confirmed  = (-not $first -or $first.Confirmed) -and (-not $second -or $second.Confirmed)
        }
    }
}
