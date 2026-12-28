# Helpers for Get-DccDecoder.ps1 and Set-DccDecoder.ps1, which dot-source this file. Not a command of its own.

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
