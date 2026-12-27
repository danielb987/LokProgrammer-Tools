<#
.SYNOPSIS
    Says what a decoder is and which address it has.

.DESCRIPTION
    Reads CV 1, 7, 8, 17, 18, 19, 20 and 29 of a decoder on the programming track, and CV 107 and 108 if CV 8 says the maker's number is in them. Nothing is written.
    A field whose CV is not confirmed stays empty, and so does the address if the decoder's CVs do not hold a valid one.

    Close the LokProgrammer software first: only one program can hold the port.
    Everything goes through Get-DccCv.ps1.

.OUTPUTS
    One object: ManufacturerId, Manufacturer, Version, Address, LongAddress, ConsistAddress and Accessory.

    Manufacturer names only the makers this works with, as in NMRA S-9.2.2, appendix A: ESU (151) and train-o-matic (78).
    Address is the one CV 29 bit 5 chooses: CV 1 (short, 1 to 127) or CV 17 and 18 (long). It is empty for an accessory decoder (CV 29 bit 7).
    ConsistAddress is from CV 19 and 20. While it is set, the locomotive takes driving commands there.

.EXAMPLE
    ./Get-DccDecoder.ps1
#>
[CmdletBinding()]
param(
    [string] $Port = 'COM7'
)

$ErrorActionPreference = 'Stop'

. $PSScriptRoot/DccCvHelpers.ps1

$decoder = Read-DccCv $Port 1, 7, 8, 17, 18, 19, 20, 29

# The values of the CVs that were confirmed.
$value = @{}

foreach ($row in $decoder.Values) {
    if ($row.Confirmed) {
        $value[$row.CV] = $row.Value
    }
}

if ($value.Count -eq 0) {
    Write-Warning 'No CV was confirmed: is a decoder on the programming track?'
}

$maker = $value[8]
$name = switch ($maker) {
    151 { 'Electronic Solutions Ulm GmbH' }
    78 { 'Tehnologistic (train-O-matic)' }
}

# CV 8 = 238: the maker's number has 12 bits, in CV 107 bits 0 to 3 and CV 108 (RCN-225).
if ($maker -eq 238) {
    $extended = Read-DccCv $Port 107, 108
    $maker = $null

    if ($extended[107].Confirmed -and $extended[108].Confirmed) {
        $maker = (($extended[107].Value -band 0x0F) -shl 8) -bor $extended[108].Value
    }
}

$address = $null
$long = $null
$accessory = $null

if ($null -ne $value[29]) {
    $accessory = [bool] ($value[29] -band 0x80)

    if (-not $accessory) {
        $long = [bool] ($value[29] -band 0x20)

        if (-not $long) {
            if ($value[1] -ge 1 -and $value[1] -le 127) {
                $address = $value[1]
            }
        } elseif ($value[17] -ge 192 -and $value[17] -le 231 -and $null -ne $value[18]) {
            # CV 17 holds the upper 6 bits, with bits 6 and 7 set; 0 is not an address.
            $number = (($value[17] -band 0x3F) -shl 8) -bor $value[18]

            if ($number -gt 0) {
                $address = $number
            }
        }
    }
}

$consist = $null

if (-not $accessory) {
    $consist = Get-DccConsistAddress $decoder
}

[pscustomobject] @{
    ManufacturerId = $maker
    Manufacturer   = $name
    Version        = $value[7]
    Address        = $address
    LongAddress    = $long
    ConsistAddress = $consist
    Accessory      = $accessory
}
