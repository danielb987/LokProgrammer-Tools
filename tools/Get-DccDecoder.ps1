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

    Without it, one object: ManufacturerId, Manufacturer, Version, Address, LongAddress, ConsistAddress and Accessory.

    Manufacturer names only the makers this works with, as in NMRA S-9.2.2, appendix A: ESU (151) and train-o-matic (78).
    Address is the one CV 29 bit 5 chooses: CV 1 (short, 1 to 127) or CV 17 and 18 (long). It is empty for an accessory decoder (CV 29 bit 7).
    ConsistAddress is from CV 19 and 20. While it is set, the locomotive takes driving commands there.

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

# Reads CVs on the programming track: a row for each. The caller switches the track off (step 6).
function Read-DccCv {
    param($Session, [int[]] $Cv)

    # Off for at least 1 s: the track may still be on from an earlier session (procedures.md, section 1, step 1).
    Invoke-LokProgrammer -Session $Session -Track Off
    Start-Sleep -Seconds 1

    # Setup (step 2): the programming track at 400 mA, as ESU's software sends it, and acknowledgement detection.
    Invoke-LokProgrammer -Session $Session -Track Programming -Current 400
    Invoke-LokProgrammer -Session $Session -Acknowledgement

    # Power-on resets (step 3), with the 3 that open the first command sequence.
    Invoke-LokProgrammer -Session $Session -Reset 28

    foreach ($number in $Cv) {
        # CV 1 is sent as 0; CVs above 256 put their two high bits into the instruction byte.
        $high = ($number - 1) -shr 8
        $low = ($number - 1) -band 0xFF

        # Eight "verify bit" packets ask "is bit n zero?"; an acknowledgement means it is (step 4).
        $value = 0

        for ($bit = 0; $bit -lt 8; $bit++) {
            $first = 0x78 -bor $high
            $data = 0xE0 -bor $bit           # 111K DBBB: K = 0, D = 0, BBB = bit
            $packet = $first, $low, $data, ($first -bxor $low -bxor $data)

            if (-not (Invoke-LokProgrammer -Session $Session -Packet $packet -Tail 3)) {
                $value = $value -bor (1 -shl $bit)
            }
        }

        # One "verify byte" packet checks the value built from the eight bits.
        $first = 0x74 -bor $high
        $packet = $first, $low, $value, ($first -bxor $low -bxor $value)
        $confirmed = Invoke-LokProgrammer -Session $Session -Packet $packet -Tail 3

        [pscustomobject] @{ CV = $number; Value = $value; Confirmed = $confirmed }
    }

    # Run-out: resets for at least 100 ms after the last window (step 5).
    Invoke-LokProgrammer -Session $Session -Reset 13
}

# The functions below take the confirmed values by CV number; a CV that was not confirmed is $null. Each returns a number, or nothing.

# The maker's number: CV 8, or if that is 238, 12 bits in CV 107, bits 0 to 3, and CV 108 (RCN-225).
function Get-DccManufacturerId {
    param([hashtable] $Value)

    if ($Value[8] -ne 238) {
        $Value[8]
    } elseif ($null -ne $Value[107] -and $null -ne $Value[108]) {
        (($Value[107] -band 0x0F) -shl 8) -bor $Value[108]
    }
}

# The address of a multi-function decoder: CV 1, or CV 17 and 18 for a long one. Nothing if they do not hold a valid one.
function Get-DccAddress {
    param([hashtable] $Value, [bool] $Long)

    if (-not $Long) {
        if ($Value[1] -ge 1 -and $Value[1] -le 127) {
            $Value[1]
        }
    } elseif ($Value[17] -ge 192 -and $Value[17] -le 231 -and $null -ne $Value[18]) {
        # CV 17 holds the upper 6 bits, with bits 6 and 7 set; 0 is not an address.
        $number = (($Value[17] -band 0x3F) -shl 8) -bor $Value[18]

        if ($number -gt 0) {
            $number
        }
    }
}

# The consist address: CV 19, and the hundreds of a long one in CV 20. Bit 7 of both means something else, and only 1 to 10239 count (RCN-225).
function Get-DccConsistAddress {
    param([hashtable] $Value)

    if ($null -eq $Value[19]) {
        return
    }

    # A decoder without CV 20 does not confirm it: it then counts as 0.
    $number = ($Value[19] -band 0x7F) + 100 * ($Value[20] -band 0x7F)

    if ($number -ge 1 -and $number -le 10239) {
        if ($null -eq $Value[20]) {
            Write-Warning 'CV 20 is not confirmed: if the decoder has it, the consist address may be longer.'
        }

        $number
    }
}

$identify = -not $PSBoundParameters.ContainsKey('Cv')
$session = Invoke-LokProgrammer -Port $Port
$warning = $null

try {
    if ($identify) {
        $rows = @(Read-DccCv $session (1, 7, 8, 17, 18, 19, 20, 29))

        # The maker's number is in these two.
        if ($rows | Where-Object { $_.CV -eq 8 -and $_.Value -eq 238 -and $_.Confirmed }) {
            $rows += Read-DccCv $session (107, 108)
        }
    } else {
        # Each row goes out as soon as its CV is read.
        Read-DccCv $session $Cv
    }
} finally {
    # However it ended: the programming track goes off.
    # Twice if need be: after a frame that went out only in part, the device takes the next one as its rest and answers neither.
    foreach ($try in 1, 2) {
        try {
            Invoke-LokProgrammer -Session $session -Track Off
            $warning = $null
            break
        } catch {
            $warning = "The track may still be on: $_"
        }
    }

    try {
        Invoke-LokProgrammer -Session $session -Close
    } catch {
        # A warning about power matters more.
        if (-not $warning) {
            $warning = "Failed to close the serial connection: $_"
        }
    }

    # Warned last: with -WarningAction Stop, a warning ends this block.
    if ($warning) {
        Write-Warning $warning
    }
}

if (-not $identify) {
    return
}

$values = @{}
$rows | Where-Object Confirmed | ForEach-Object { $values[$_.CV] = $_.Value }

if ($values.Count -eq 0) {
    Write-Warning 'No CV was confirmed: is a decoder on the programming track?'
}

$maker = Get-DccManufacturerId $values
$name = switch ($maker) {
    151 { 'Electronic Solutions Ulm GmbH' }
    78 { 'Tehnologistic (train-O-matic)' }
}

# CV 29 says what the address is: bit 7 an accessory decoder, whose address is not read here, bit 5 a long one.
$accessory = $null
$long = $null
$address = $null

if ($null -ne $values[29]) {
    $accessory = [bool] ($values[29] -band 0x80)

    if (-not $accessory) {
        $long = [bool] ($values[29] -band 0x20)
        $address = Get-DccAddress $values $long
    }
}

$consist = if (-not $accessory) { Get-DccConsistAddress $values }

[pscustomobject] @{
    ManufacturerId = $maker
    Manufacturer   = $name
    Version        = $values[7]
    Address        = $address
    LongAddress    = $long
    ConsistAddress = $consist
    Accessory      = $accessory
}
