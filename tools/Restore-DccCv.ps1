<#
.SYNOPSIS
    Writes a CV file back to a decoder.

.DESCRIPTION
    Writes a file as Backup-DccCv.ps1 wrote it to a decoder on the programming track: only the CVs that differ, in ascending order, each checked.

    The whole file is checked first. Then CV 7 and CV 8 are read: if they differ from the file's, or the file has no confirmed ones, it stops; -Force restores all the same. CV 29 is read again at the end, and put back if writing CV 1 changed it.
    Never written: CV 7 and CV 8, and the lock, CV 15 and CV 16, whose differences are reported. Rows unconfirmed in the file are skipped. CV 31 and CV 32 choose the pages; they are set last, to the file's values or as they were. A page is written only once CV 31 and CV 32 read back as its own.

    -WhatIf lists what would be written and writes nothing. It still reads the decoder, so it needs the port; pages are not compared then, since reading one writes CV 31 and CV 32. -Confirm asks before each CV.

    Close the LokProgrammer software first: only one program can hold the port.
    Everything goes through Get-DccCv.ps1 and Set-DccCv.ps1.

.PARAMETER Path
    The file to write to the decoder.

.PARAMETER Force
    Restore even if CV 7 or CV 8 differ from the file, or the file has no confirmed ones.

.OUTPUTS
    One row per CV written: Page, CV, Value and Confirmed.

.EXAMPLE
    ./Restore-DccCv.ps1 -Path decoder.csv -WhatIf

.EXAMPLE
    ./Restore-DccCv.ps1 -Path decoder.csv -Confirm
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $Port = 'COM7',
    [Parameter(Mandatory)] [string] $Path,
    [switch] $Force
)

$ErrorActionPreference = 'Stop'

. $PSScriptRoot/DccCvHelpers.ps1

# The whole file is checked before the port opens.
$file = @(Import-DccCvFile $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path))
$wanted = @{}

foreach ($row in $file) {
    $wanted[(Get-DccCvKey $row)] = $row
}

# The same decoder, or one of the same kind and software: CV 8 is the maker, CV 7 the version.
$decoder = Read-DccCv $Port 7, 8

if (-not ($decoder[7].Confirmed -and $decoder[8].Confirmed)) {
    throw 'CV 7 and CV 8 are not confirmed: is a decoder on the programming track?'
}

$mismatch = @(
    foreach ($number in 7, 8) {
        $row = $wanted["/:$number"]

        if (-not $row.Confirmed) {
            "the file has no confirmed CV $number"
        } elseif ($row.Value -ne $decoder[$number].Value) {
            "CV $number is $($decoder[$number].Value) on the decoder and $($row.Value) in the file"
        }
    }
)

if ($mismatch -and -not $Force) {
    throw "This may not be the file's decoder: $($mismatch -join '; '). -Force restores all the same."
}

$skipped = @($file | Where-Object { -not $_.Confirmed })

if ($skipped) {
    Write-Warning "Skipped, unconfirmed in the file: $(@($skipped | ForEach-Object { Get-DccCvName $_ }) -join ', ')."
}

# Never written as they stand: the maker and version, the lock, and the pointers.
$candidates = @($file | Where-Object { $_.Confirmed -and $_.CV -notin 7, 8, 15, 16, 31, 32 })
$pages = @($candidates | Where-Object { $null -ne $_.CV31 } | ForEach-Object { '{0}/{1}' -f $_.CV31, $_.CV32 } | Select-Object -Unique)

$filePointer = $null

if ($wanted['/:31'].Confirmed -and $wanted['/:32'].Confirmed) {
    $filePointer = $wanted['/:31'].Value, $wanted['/:32'].Value
}

# What the decoder holds now, of the CVs outside pages: also CV 29 before CV 1 is written, and the pointers.
$numbers = @($candidates | Where-Object { $null -eq $_.CV31 } | ForEach-Object { $_.CV })
$numbers += @(15, 16 | Where-Object { $wanted["/:$_"].Confirmed })

if (1 -in $numbers) {
    $numbers += 29
}

if ($pages -or $filePointer) {
    $numbers += 31, 32
}

$present = @{}

if ($numbers) {
    $present = Read-DccCv $Port ($numbers | Sort-Object -Unique)
}

foreach ($number in 15, 16) {
    $row = $wanted["/:$number"]

    if ($row.Confirmed -and $present[$number].Confirmed -and $row.Value -ne $present[$number].Value) {
        Write-Warning "The lock, CV $number, is $($present[$number].Value) on the decoder and $($row.Value) in the file. It is not written."
    }
}

$pointer = $null

if ($present[31].Confirmed -and $present[32].Confirmed) {
    $pointer = $present[31].Value, $present[32].Value
}

if ($pages -and -not $pointer) {
    throw 'CV 31 and CV 32 are not confirmed, so they could not be put back: no page is touched.'
}

# A CV is written if the decoder holds another value, or could not be read.
$changes = @(
    foreach ($row in $candidates | Where-Object { $null -eq $_.CV31 } | Sort-Object CV) {
        if (-not $present[$row.CV].Confirmed -or $present[$row.CV].Value -ne $row.Value) {
            $row
        }
    }
)

$touched = $false
$pointersApproved = $false
$done = $false
$unconfirmed = [System.Collections.Generic.List[string]]::new()

# A written row, returned as it comes and remembered if it is not confirmed.
function Write-DccCvRow {
    param([string] $Page)

    process {
        if (-not $_.Confirmed) {
            $unconfirmed.Add($(if ($Page) { "CV $($_.CV) of page $Page" } else { "CV $($_.CV)" }))
        }

        [pscustomobject] @{ Page = $Page; CV = $_.CV; Value = $_.Value; Confirmed = $_.Confirmed }
    }
}

try {
    if ($pages -and $WhatIfPreference) {
        Write-Warning "Not compared with -WhatIf: page $($pages -join ', '), since reading a page writes CV 31 and CV 32."
    } else {
        foreach ($name in $pages) {
            $page = ConvertFrom-DccCvPage $name
            $rows = @($candidates | Where-Object { ('{0}/{1}' -f $_.CV31, $_.CV32) -eq $name } | Sort-Object CV)

            $touched = $true
            $null = & $PSScriptRoot/Set-DccCv.ps1 -Port $Port -Cv 31, 32 -Value $page.CV31, $page.CV32 -Confirm:$false -WhatIf:$false
            $read = Read-DccCv $Port (@(31, 32) + $rows.CV)
            Assert-DccCvPointer $read $page

            $changes += @($rows | Where-Object { -not $read[$_.CV].Confirmed -or $read[$_.CV].Value -ne $_.Value })
        }
    }

    # Every question comes before the first write, while the track is off.
    $approved = @(
        foreach ($row in $changes) {
            if ($PSCmdlet.ShouldProcess((Get-DccCvName $row), "Write $($row.Value)")) {
                $row
            }
        }
    )

    if ($filePointer -and -not ($pointer -and $filePointer[0] -eq $pointer[0] -and $filePointer[1] -eq $pointer[1])) {
        $pointersApproved = $PSCmdlet.ShouldProcess('CV 31 and CV 32', "Write $($filePointer[0]) and $($filePointer[1])")
    }

    $outside = @($approved | Where-Object { $null -eq $_.CV31 })

    if ($outside) {
        & $PSScriptRoot/Set-DccCv.ps1 -Port $Port -Cv $outside.CV -Value $outside.Value -Confirm:$false -WhatIf:$false | Write-DccCvRow
    }

    # Writing CV 1 may clear CV 29's bit 5: CV 29 is to be the file's value, if it was approved, else what it was.
    if (1 -in $outside.CV) {
        $intended = @($outside | Where-Object { $_.CV -eq 29 }).Value

        if ($null -eq $intended -and $present[29].Confirmed) {
            $intended = $present[29].Value
        }

        if ($null -eq $intended) {
            Write-Warning 'CV 29 could not be read before CV 1 was written, which may have cleared its bit 5: check it.'
        } else {
            $now = (Read-DccCv $Port 29)[29]

            if ((-not $now.Confirmed -or $now.Value -ne $intended) -and $PSCmdlet.ShouldProcess('CV 29', "Write $intended, as before CV 1 changed it")) {
                & $PSScriptRoot/Set-DccCv.ps1 -Port $Port -Cv 29 -Value $intended -Confirm:$false -WhatIf:$false | Write-DccCvRow
            }
        }
    }

    foreach ($name in $pages) {
        $rows = @($approved | Where-Object { $null -ne $_.CV31 -and ('{0}/{1}' -f $_.CV31, $_.CV32) -eq $name })

        if (-not $rows) {
            continue
        }

        # The pointers first, and the page's CVs only if both read back: with a wrong pointer they would land on another page.
        $page = ConvertFrom-DccCvPage $name
        $pointers = @(& $PSScriptRoot/Set-DccCv.ps1 -Port $Port -Cv 31, 32 -Value $page.CV31, $page.CV32 -Confirm:$false -WhatIf:$false)

        if (-not ($pointers[0].Confirmed -and $pointers[1].Confirmed)) {
            throw "CV 31 and CV 32 were not confirmed as $($page.CV31) and $($page.CV32): nothing is written to page $name or after it."
        }

        & $PSScriptRoot/Set-DccCv.ps1 -Port $Port -Cv $rows.CV -Value $rows.Value -Confirm:$false -WhatIf:$false | Write-DccCvRow -Page $name
    }

    $done = $true
} finally {
    # The pointers last: the file's values if they were approved and the writes went through, else as they were.
    $last = if ($done -and $pointersApproved) { $filePointer } else { $pointer }
    $warning = $null

    if (($touched -or ($done -and $pointersApproved)) -and $last) {
        try {
            $written = @(& $PSScriptRoot/Set-DccCv.ps1 -Port $Port -Cv 31, 32 -Value $last -Confirm:$false -WhatIf:$false)

            if ($done -and $pointersApproved) {
                $written | Write-DccCvRow
            } elseif (@($written | Where-Object { $_.Confirmed }).Count -ne 2) {
                $warning = 'the write was not confirmed'
            }
        } catch {
            $warning = $_.Exception.Message
        }

        if ($warning) {
            Write-Warning "CV 31 and CV 32 may not be $($last[0]) and $($last[1]): $warning"
        }
    }
}

if ($unconfirmed.Count -gt 0) {
    Write-Warning "Not confirmed: $($unconfirmed -join ', '). Read them again with Get-DccCv.ps1."
}
