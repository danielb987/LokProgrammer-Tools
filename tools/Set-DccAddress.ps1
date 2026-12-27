<#
.SYNOPSIS
    Gives a locomotive decoder an address.

.DESCRIPTION
    Writes the address of a decoder on the programming track: 1 to 127 as the short address, in CV 1, and 128 to 10239 as the long one, in CV 17 and 18. CV 29 bit 5 is set to match, its other bits stay, and CV 29 is written last, only once the address is confirmed. Each CV written is then read back.
    An accessory decoder (CV 29 bit 7) is left alone. A consist address (CV 19 and 20) stays as it is: while it is set, the locomotive takes driving commands there, so a warning says so.

    -WhatIf and -Confirm ask about the address as a whole, before the port opens.

    Close the LokProgrammer software first: only one program can hold the port.
    Everything goes through Get-DccCv.ps1 and Set-DccCv.ps1.

.PARAMETER Address
    The new address, 1 to 10239. A command station sends 1 to 127 as short and 128 and up as long addresses.

.OUTPUTS
    One row per CV written: CV, Value and Confirmed, which is true if the CV read back as written.

.EXAMPLE
    ./Set-DccAddress.ps1 -Address 1013

.EXAMPLE
    ./Set-DccAddress.ps1 -Address 3 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $Port = 'COM7',
    [Parameter(Mandatory)] [ValidateRange(1, 10239)] [int] $Address
)

$ErrorActionPreference = 'Stop'

. $PSScriptRoot/DccCvHelpers.ps1

$long = $Address -gt 127
$kind = if ($long) { 'long' } else { 'short' }

if (-not $PSCmdlet.ShouldProcess('the decoder on the programming track', "Write the $kind address $Address")) {
    return
}

# CV 29 first: its bits stay, and an accessory decoder has no locomotive address.
$decoder = Read-DccCv $Port 29, 19, 20

if (-not $decoder[29].Confirmed) {
    throw 'CV 29 is not confirmed: is a decoder on the programming track?'
}

$configuration = $decoder[29].Value

if ($configuration -band 0x80) {
    throw "CV 29 is ${configuration}: bit 7 marks an accessory decoder, which has no locomotive address."
}

$consist = Get-DccConsistAddress $decoder

if ($consist) {
    Write-Warning "The decoder is in a consist at address ${consist}: it takes driving commands there, not at $Address, until CV 19 and 20 are 0."
}

if ($long) {
    $cvs = 17, 18
    $values = (0xC0 -bor ($Address -shr 8)), ($Address -band 0xFF)
    $bits = $configuration -bor 0x20
} else {
    $cvs = , 1
    $values = , $Address
    $bits = $configuration -band 0xDF
}

$written = & $PSScriptRoot/Set-DccCv.ps1 -Port $Port -Cv $cvs -Value $values -Confirm:$false -WhatIf:$false

# CV 29 last, and only once the other CVs are confirmed: a failed write must not switch over to a half-written address.
if (@($written | Where-Object { -not $_.Confirmed }).Count -eq 0) {
    $null = & $PSScriptRoot/Set-DccCv.ps1 -Port $Port -Cv 29 -Value $bits -Confirm:$false -WhatIf:$false
    $cvs += 29
    $values += $bits
} else {
    Write-Warning 'The address was not confirmed, so CV 29 is left as it was.'
}

# Everything read back: writing one CV can change another.
$read = Read-DccCv $Port $cvs
$wrong = @()

for ($i = 0; $i -lt $cvs.Count; $i++) {
    $row = $read[$cvs[$i]]
    $confirmed = $row.Confirmed -and $row.Value -eq $values[$i]

    if (-not $confirmed) {
        $wrong += "CV $($cvs[$i])"
    }

    [pscustomobject] @{ CV = $cvs[$i]; Value = $values[$i]; Confirmed = $confirmed }
}

if ($wrong) {
    Write-Warning "Not confirmed: $($wrong -join ', '). Get-DccDecoder.ps1 shows the address the decoder has now."
}
