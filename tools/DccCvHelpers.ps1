# Helpers for the CV tools in this folder, which dot-source this file. Not a command of its own.
#
# A CV file is CSV, comma-separated, UTF-8 with BOM, with the columns CV31, CV32, CV, Value and Confirmed. Outside pages, CV31 and CV32 are empty and CV is 1 to 256. On a page, they hold its pointers and CV is 257 to 512.

# A page as "CV31/CV32", each 0 to 255.
function ConvertFrom-DccCvPage {
    param([string] $Page)

    if ($Page -notmatch '^(\d{1,3})/(\d{1,3})$' -or [int] $Matches[1] -gt 255 -or [int] $Matches[2] -gt 255) {
        throw "A page is CV31/CV32, each 0 to 255, as 16/0; not '$Page'."
    }

    $pointer = @{ CV31 = [int] $Matches[1]; CV32 = [int] $Matches[2] }

    # Page 0/0 is CV 1 to 256 again, and page 0/2 is CV 513 to 768, where accessory decoders may keep CV 7 and 8
    # (RCN-225): a write there would reach other CVs under other numbers.
    if ($pointer.CV31 -eq 0 -and $pointer.CV32 -in 0, 2) {
        throw "Page $($pointer.CV31)/$($pointer.CV32) is refused: it reaches other CVs under other numbers (RCN-225)."
    }

    return $pointer
}

# One key per CV and page; CV31 and CV32 are $null outside pages.
function Get-DccCvKey {
    param($Row)

    return '{0}/{1}:{2}' -f $Row.CV31, $Row.CV32, $Row.CV
}

# A CV's name in messages.
function Get-DccCvName {
    param($Row)

    if ($null -eq $Row.CV31) {
        return "CV $($Row.CV)"
    }

    return "CV $($Row.CV) of page $($Row.CV31)/$($Row.CV32)"
}

# A number of a file, within a range.
function ConvertTo-DccCvNumber {
    param([string] $Text, [int] $Minimum, [int] $Maximum, [string] $What)

    if ($Text -notmatch '^\d{1,4}$' -or [int] $Text -lt $Minimum -or [int] $Text -gt $Maximum) {
        throw "${What} is $Minimum to $Maximum, not '$Text'."
    }

    return [int] $Text
}

# The rows of a CV file, checked whole: its columns, its numbers, and no CV twice.
function Import-DccCvFile {
    param([string] $Path)

    $records = @(Import-Csv -LiteralPath $Path)

    if ($records.Count -eq 0) {
        throw "$Path holds no CVs."
    }

    $columns = 'CV31', 'CV32', 'CV', 'Value', 'Confirmed'
    $names = @($records[0].PSObject.Properties.Name)

    if (Compare-Object -ReferenceObject $columns -DifferenceObject $names) {
        throw "$Path has the columns $($names -join ', '), not $($columns -join ', ')."
    }

    $seen = @{}
    $line = 1

    foreach ($record in $records) {
        $line++
        $where = "$Path, line $line"
        $pointer = $null

        if ($record.CV31 -or $record.CV32) {
            try {
                $pointer = ConvertFrom-DccCvPage "$($record.CV31)/$($record.CV32)"
            } catch {
                throw "${where}: $($_.Exception.Message)"
            }
        }

        if ($pointer) {
            $number = ConvertTo-DccCvNumber -Text $record.CV -Minimum 257 -Maximum 512 -What "${where}: a page's CV"
        } else {
            $number = ConvertTo-DccCvNumber -Text $record.CV -Minimum 1 -Maximum 256 -What "${where}: a CV outside pages"
        }

        if ($record.Confirmed -notin 'True', 'False') {
            throw "${where}: Confirmed is True or False, not '$($record.Confirmed)'."
        }

        $row = [pscustomobject] @{
            CV31      = $(if ($pointer) { $pointer.CV31 })
            CV32      = $(if ($pointer) { $pointer.CV32 })
            CV        = $number
            Value     = ConvertTo-DccCvNumber -Text $record.Value -Minimum 0 -Maximum 255 -What "${where}: a value"
            Confirmed = $record.Confirmed -eq 'True'
        }

        $key = Get-DccCvKey $row

        if ($seen.ContainsKey($key)) {
            throw "${where}: $(Get-DccCvName $row) is listed twice."
        }

        $seen[$key] = $true
        $row
    }
}

function Export-DccCvFile {
    param([object[]] $Row, [string] $Path)

    $lines = $Row | Sort-Object CV31, CV32, CV | Select-Object CV31, CV32, CV, Value, Confirmed | ConvertTo-Csv -NoTypeInformation
    [System.IO.File]::WriteAllText($Path, ($lines -join "`n") + "`n", [System.Text.UTF8Encoding]::new($true))
}

# CVs of the decoder on the programming track, as a table from each CV to its row.
function Read-DccCv {
    param([string] $Port, [int[]] $Cv)

    $read = @{}

    foreach ($row in & $PSScriptRoot/Get-DccCv.ps1 -Port $Port -Cv $Cv) {
        $read[$row.CV] = $row
    }

    return $read
}

# The consist address that CV 19 and 20 give, or nothing (RCN-225): CV 20 holds the hundreds of a long one, bit 7 of both
# means something else, and only 1 to 10239 count. A decoder without CV 20 does not confirm it, so CV 20 then counts as 0.
function Get-DccConsistAddress {
    param([hashtable] $Read)

    if (-not $Read[19].Confirmed) {
        return
    }

    $address = $Read[19].Value -band 0x7F

    if ($Read[20].Confirmed) {
        $address += 100 * ($Read[20].Value -band 0x7F)
    }

    if ($address -lt 1 -or $address -gt 10239) {
        return
    }

    if (-not $Read[20].Confirmed) {
        Write-Warning 'CV 20 is not confirmed: if the decoder has it, the consist address may be longer.'
    }

    return $address
}

# A page written and then read back, CV 31 and 32 with its CVs, must still be chosen.
function Assert-DccCvPointer {
    param([hashtable] $Read, [hashtable] $Pointer)

    if (-not ($Read[31].Confirmed -and $Read[32].Confirmed -and $Read[31].Value -eq $Pointer.CV31 -and $Read[32].Value -eq $Pointer.CV32)) {
        throw "The decoder does not show page $($Pointer.CV31)/$($Pointer.CV32): CV 31 and CV 32 read $($Read[31].Value) and $($Read[32].Value)."
    }
}
