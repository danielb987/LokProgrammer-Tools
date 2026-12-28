<#
.SYNOPSIS
    Says what a decoder is and which address it has, or reads its CVs.

.DESCRIPTION
    For a decoder on an ESU LokProgrammer's programming track. Nothing is written.

    Without -Cv: reads CV 1, 7, 8, 17, 18, 19, 20 and 29, and CV 107 and 108 if CV 8 says the maker's number is in them, and returns what they say. A field whose CV is not confirmed stays empty, and so does the address if the decoder's CVs do not hold a valid one.
    With -Cv: reads these CVs. Each is read bit by bit with RCN-216's direct-mode packets, then checked with "verify byte". The sequence: procedures.md, section 1. Reading a CV: section 2.

    Close the LokProgrammer software first: only one program can hold the port.
    Everything goes through Invoke-LokProgrammer.

.PARAMETER Cv
    The CVs to read, each 1 to 1024, in the order given. A range goes in parentheses: -Cv (1..256).

.OUTPUTS
    With -Cv, one row per CV: CV, Value and Confirmed.

    Without it, one object: ManufacturerId, Manufacturer, Version, Address, LongAddress, ConsistAddress, Accessory and Configuration.

    Manufacturer names only the makers this works with, as in NMRA S-9.2.2, appendix A: ESU (151) and train-o-matic (78).
    Address is the one CV 29 bit 5 chooses: CV 1 (short, 1 to 127) or CV 17 and 18 (long). It is empty for an accessory decoder (CV 29 bit 7).
    ConsistAddress is from CV 19 and 20. While it is set, the locomotive takes driving commands there.
    Configuration is CV 29 as a whole.

.EXAMPLE
    ./Get-DccDecoder.ps1

.EXAMPLE
    ./Get-DccDecoder.ps1 -Port COM7 -Cv 8, 7

.EXAMPLE
    ./Get-DccDecoder.ps1 -Cv (1..256) | Export-Csv decoder.csv -NoTypeInformation

    Saves CV 1 to 256. Writing them back: docs/tools.md, "Saving, comparing and restoring CVs".
#>
[CmdletBinding()]
param(
    [string] $Port = 'COM7',
    [ValidateRange(1, 1024)] [int[]] $Cv
)

$ErrorActionPreference = 'Stop'

Import-Module $PSScriptRoot/../scripts/LokProgrammer.psm1 -Scope Local

# Reads CVs in one session: a row for each.
function Read-Cv {
    param([int[]] $Cv)
    $session = Invoke-LokProgrammer -Port $Port

    try {
        # Off for at least 1 s: the track may still be on from an earlier session (step 1).
        Invoke-LokProgrammer -Session $session -Track Off
        Start-Sleep -Seconds 1

        # Setup (step 2): the programming track at 400 mA, as ESU's software sends it, and acknowledgement detection.
        Invoke-LokProgrammer -Session $session -Track Programming -Current 400
        Invoke-LokProgrammer -Session $session -Acknowledgement

        # Power-on resets (step 3), with the 3 that open the first command sequence.
        Invoke-LokProgrammer -Session $session -Reset 28

        foreach ($number in $Cv) {
            # CV 1 is sent as 0; CVs above 256 put their two high bits into the instruction byte.
            $index = $number - 1
            $high = $index -shr 8
            $low = $index -band 0xFF

            # Eight "verify bit" packets ask "is bit n zero?"; an acknowledgement means it is.
            $value = 0

            for ($bit = 0; $bit -lt 8; $bit++) {
                $first = 0x78 -bor $high
                $data = 0xE0 -bor $bit           # 111K DBBB: K = 0, D = 0, BBB = bit
                $check = $first -bxor $low -bxor $data

                if (-not (Invoke-LokProgrammer -Session $session -Packet $first, $low, $data, $check -Tail 3)) {
                    $value = $value -bor (1 -shl $bit)
                }
            }

            # One "verify byte" packet checks the value built from the eight bits.
            $first = 0x74 -bor $high
            $check = $first -bxor $low -bxor $value
            $confirmed = Invoke-LokProgrammer -Session $session -Packet $first, $low, $value, $check -Tail 3

            [pscustomobject] @{ CV = $number; Value = $value; Confirmed = $confirmed }
        }

        # Run-out: resets for at least 100 ms after the last window (step 5).
        Invoke-LokProgrammer -Session $session -Reset 13
    } finally {
        # Off (step 6), however the read ended.
        try {
            Invoke-LokProgrammer -Session $session -Track Off
        } catch {
            Write-Warning "The track may still be on: $_"
        }

        Invoke-LokProgrammer -Session $session -Close
    }
}

if ($PSBoundParameters.ContainsKey('Cv')) {
    Read-Cv $Cv
    return
}

# The values of the CVs that were confirmed; $null for the others.
$cvs = @{}
Read-Cv 1, 7, 8, 17, 18, 19, 20, 29 | Where-Object Confirmed | ForEach-Object { $cvs[$_.CV] = $_.Value }

if ($cvs.Count -eq 0) {
    Write-Warning 'No CV was confirmed: is a decoder on the programming track?'
}

$maker = $cvs[8]
$name = switch ($maker) {
    151 { 'Electronic Solutions Ulm GmbH' }
    78 { 'Tehnologistic (train-O-matic)' }
}

# CV 8 = 238: the maker's number has 12 bits, in CV 107 bits 0 to 3 and CV 108 (RCN-225).
if ($maker -eq 238) {
    $maker = $null
    Read-Cv 107, 108 | Where-Object Confirmed | ForEach-Object { $cvs[$_.CV] = $_.Value }

    if ($null -ne $cvs[107] -and $null -ne $cvs[108]) {
        $maker = (($cvs[107] -band 0x0F) -shl 8) -bor $cvs[108]
    }
}

$address = $null
$long = $null
$accessory = $null

if ($null -ne $cvs[29]) {
    $accessory = [bool] ($cvs[29] -band 0x80)

    if (-not $accessory) {
        $long = [bool] ($cvs[29] -band 0x20)

        if (-not $long) {
            if ($cvs[1] -ge 1 -and $cvs[1] -le 127) {
                $address = $cvs[1]
            }
        } elseif ($cvs[17] -ge 192 -and $cvs[17] -le 231 -and $null -ne $cvs[18]) {
            # CV 17 holds the upper 6 bits, with bits 6 and 7 set; 0 is not an address.
            $number = (($cvs[17] -band 0x3F) -shl 8) -bor $cvs[18]

            if ($number -gt 0) {
                $address = $number
            }
        }
    }
}

# CV 20 holds the hundreds of a long consist address, bit 7 of CV 19 and 20 means something else, and only 1 to 10239 count (RCN-225).
$consist = $null

if (-not $accessory -and $null -ne $cvs[19]) {
    # A decoder without CV 20 does not confirm it: it then counts as 0.
    $number = ($cvs[19] -band 0x7F) + 100 * ($cvs[20] -band 0x7F)

    if ($number -ge 1 -and $number -le 10239) {
        $consist = $number

        if ($null -eq $cvs[20]) {
            Write-Warning 'CV 20 is not confirmed: if the decoder has it, the consist address may be longer.'
        }
    }
}

[pscustomobject] @{
    ManufacturerId = $maker
    Manufacturer   = $name
    Version        = $cvs[7]
    Address        = $address
    LongAddress    = $long
    ConsistAddress = $consist
    Accessory      = $accessory
    Configuration  = $cvs[29]
}
