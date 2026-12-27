<#
.SYNOPSIS
    Saves a decoder's CVs to a file.

.DESCRIPTION
    Reads CVs of a decoder on the programming track and writes them to a CSV file, with whether each was confirmed: Compare-DccCv.ps1 compares two such files, Restore-DccCv.ps1 writes one back.

    Without -Page, it reads CV 1 to 256, or the CVs of -Cv, and writes nothing to the decoder. With -Page, it also reads CV 257 to 512 of each page: it writes CV 31 and CV 32 to choose the page, and puts back their old values at the end.
    256 CVs take about 3 minutes.

    Close the LokProgrammer software first: only one program can hold the port.
    Everything goes through Get-DccCv.ps1 and Set-DccCv.ps1.

.PARAMETER Path
    The file to write. It appears only once everything is read.

.PARAMETER Cv
    The CVs outside pages, 1 to 256; all of them by default.

.PARAMETER Page
    Pages to read as well, each as CV31/CV32, such as 16/0. Pages 0/0 and 0/2 are refused: they reach other CVs under other numbers.

.PARAMETER Force
    Overwrite an existing file.

.OUTPUTS
    The file.

.EXAMPLE
    ./Backup-DccCv.ps1 -Path decoder.csv

.EXAMPLE
    ./Backup-DccCv.ps1 -Path decoder.csv -Page 16/0, 16/1 -Force
#>
[CmdletBinding()]
param(
    [string] $Port = 'COM7',
    [Parameter(Mandatory)] [string] $Path,
    [ValidateRange(1, 256)] [int[]] $Cv = (1..256),
    [string[]] $Page = @(),
    [switch] $Force
)

$ErrorActionPreference = 'Stop'

. $PSScriptRoot/DccCvHelpers.ps1

# The call is checked before the port opens.
$pages = @(foreach ($name in $Page) { ConvertFrom-DccCvPage $name })

if (@($pages | ForEach-Object { '{0}/{1}' -f $_.CV31, $_.CV32 } | Select-Object -Unique).Count -ne $pages.Count) {
    throw 'A page is listed twice.'
}

$file = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path)

if (Test-Path -LiteralPath $file -PathType Container) {
    throw "$file is a folder."
}

if ((Test-Path -LiteralPath $file) -and -not $Force) {
    throw "$file exists. -Force overwrites it."
}

if (-not (Test-Path -LiteralPath ([System.IO.Path]::GetDirectoryName($file)) -PathType Container)) {
    throw "There is no folder $([System.IO.Path]::GetDirectoryName($file))."
}

# A decoder that answers, and with pages, pointers that can be put back.
$decoder = Read-DccCv $Port (@(8) + $(if ($pages) { 31, 32 }))

if (-not $decoder[8].Confirmed) {
    throw 'CV 8 is not confirmed: is a decoder on the programming track?'
}

if ($pages -and -not ($decoder[31].Confirmed -and $decoder[32].Confirmed)) {
    throw 'CV 31 and CV 32 are not confirmed, so they could not be put back: no page is read.'
}

$rows = [System.Collections.Generic.List[object]]::new()
$numbers = @($Cv | Sort-Object -Unique)
$total = $numbers.Count + 256 * $pages.Count

& $PSScriptRoot/Get-DccCv.ps1 -Port $Port -Cv $numbers | ForEach-Object {
    $rows.Add([pscustomobject] @{ CV31 = $null; CV32 = $null; CV = $_.CV; Value = $_.Value; Confirmed = $_.Confirmed })
    Write-Progress -Activity 'Reading CVs' -Status "CV $($_.CV)" -PercentComplete (100 * $rows.Count / $total)
}

$touched = $false

try {
    foreach ($pointer in $pages) {
        $touched = $true
        $null = & $PSScriptRoot/Set-DccCv.ps1 -Port $Port -Cv 31, 32 -Value $pointer.CV31, $pointer.CV32 -Confirm:$false -WhatIf:$false

        # CV 31 and 32 with the page, in one session: a decoder that does not keep them would show another page.
        $read = @{}

        & $PSScriptRoot/Get-DccCv.ps1 -Port $Port -Cv (@(31, 32) + (257..512)) | ForEach-Object {
            $read[$_.CV] = $_
            Write-Progress -Activity 'Reading CVs' -Status "CV $($_.CV) of page $($pointer.CV31)/$($pointer.CV32)" -PercentComplete (100 * ($rows.Count + $read.Count - 2) / $total)
        }

        Assert-DccCvPointer $read $pointer

        foreach ($number in 257..512) {
            $rows.Add([pscustomobject] @{ CV31 = $pointer.CV31; CV32 = $pointer.CV32; CV = $number; Value = $read[$number].Value; Confirmed = $read[$number].Confirmed })
        }
    }
} finally {
    Write-Progress -Activity 'Reading CVs' -Completed

    # The pointers back as they were, however the reading ended.
    if ($touched) {
        $warning = $null

        try {
            $restored = & $PSScriptRoot/Set-DccCv.ps1 -Port $Port -Cv 31, 32 -Value $decoder[31].Value, $decoder[32].Value -Confirm:$false -WhatIf:$false

            if (@($restored | Where-Object { $_.Confirmed }).Count -ne 2) {
                $warning = 'the write was not confirmed'
            }
        } catch {
            $warning = $_.Exception.Message
        }

        if ($warning) {
            Write-Warning "CV 31 and CV 32 may not be back to $($decoder[31].Value) and $($decoder[32].Value): $warning"
        }
    }
}

Export-DccCvFile $rows $file

$unconfirmed = @($rows | Where-Object { -not $_.Confirmed }).Count

if ($unconfirmed) {
    Write-Warning "CVs not confirmed: $unconfirmed of $($rows.Count) (column Confirmed)."
}

Get-Item -LiteralPath $file
