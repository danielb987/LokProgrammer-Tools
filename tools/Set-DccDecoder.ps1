<#
.SYNOPSIS
    Gives a locomotive decoder an address, or writes its CVs.

.DESCRIPTION
    For a decoder on an ESU LokProgrammer's programming track. Each CV is written with RCN-216's direct-mode "write byte" packet, then checked with "verify byte". The sequence: procedures.md, section 1. Writing a CV: section 3.

    -Address: 1 to 127 goes into CV 1 as the short address, 128 to 10239 into CV 17 and 18 as the long one. CV 29 bit 5 is set to match, its other bits stay, and CV 29 is written last, only once the address is confirmed. An accessory decoder (CV 29 bit 7) is left alone. A consist address (CV 19 and 20) stays as it is: while it is set, the locomotive takes driving commands there, so a warning says so.
    -Cv and -Value: CV 7 and CV 8 hold the decoder's version and maker and cannot be changed; a write to them is a command, and a write to CV 8 resets the decoder. RCN-216 gives them a 1 s window, and nothing reads back, so they are not verified.

    -WhatIf and -Confirm ask before the port opens: once for an address, else for each CV.

    Close the LokProgrammer software first: only one program can hold the port.
    Everything goes through Invoke-LokProgrammer.

.PARAMETER Address
    The new address, 1 to 10239. A command station sends 1 to 127 as short and 128 and up as long addresses.

.PARAMETER Cv
    The CVs to write, each 1 to 1024.

.PARAMETER Value
    The values, each 0 to 255: one for each CV of -Cv, in the same order.

.OUTPUTS
    One row per CV written: CV, Value, Acknowledged and Confirmed, which is true if the CV read back as written.

.EXAMPLE
    ./Set-DccDecoder.ps1 -Address 1013

.EXAMPLE
    ./Set-DccDecoder.ps1 -Port COM7 -Cv 29 -Value 6

.EXAMPLE
    ./Set-DccDecoder.ps1 -Cv 3, 4 -Value 10, 12

.EXAMPLE
    ./Set-DccDecoder.ps1 -Cv 29 -Value 6 -WhatIf

    Says what it would write, and opens no port. With -Confirm in its place, it asks before each CV.
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Address')]
param(
    [string] $Port = 'COM7',
    [Parameter(Mandatory, ParameterSetName = 'Address')] [ValidateRange(1, 10239)] [int] $Address,
    [Parameter(Mandatory, ParameterSetName = 'Cv')] [ValidateRange(1, 1024)] [int[]] $Cv,
    [Parameter(Mandatory, ParameterSetName = 'Cv')] [ValidateRange(0, 255)] [int[]] $Value
)

$ErrorActionPreference = 'Stop'

Import-Module $PSScriptRoot/../scripts/LokProgrammer.psm1 -Scope Local

# -WhatIf and -Confirm: every question comes before the port opens, so the track is never on while one waits for its answer.
# $writes holds the positions in -Cv of the writes to carry out.
if ($PSCmdlet.ParameterSetName -eq 'Address') {
    $long = $Address -gt 127
    $kind = if ($long) { 'long' } else { 'short' }

    if (-not $PSCmdlet.ShouldProcess('the decoder on the programming track', "Write the $kind address $Address")) {
        return
    }

    $decoder = & $PSScriptRoot/Get-DccDecoder.ps1 -Port $Port
    $configuration = $decoder.Configuration

    if ($null -eq $configuration) {
        throw 'CV 29 is not confirmed: is a decoder on the programming track?'
    }

    if ($decoder.Accessory) {
        throw "CV 29 is ${configuration}: bit 7 marks an accessory decoder, which has no locomotive address."
    }

    if ($decoder.ConsistAddress) {
        Write-Warning "The decoder is in a consist at address $($decoder.ConsistAddress): it takes driving commands there, not at $Address, until CV 19 and 20 are 0."
    }

    # The address as CVs, CV 29 last.
    if ($long) {
        $Cv = 17, 18, 29
        $Value = (0xC0 -bor ($Address -shr 8)), ($Address -band 0xFF), ($configuration -bor 0x20)
    } else {
        $Cv = 1, 29
        $Value = $Address, ($configuration -band 0xDF)
    }

    $writes = @(0..($Cv.Count - 1))
} else {
    # Nothing is sent for a call that cannot be carried out.
    if ($Cv.Count -ne $Value.Count) {
        throw '-Cv and -Value need the same number of items: each CV gets its value.'
    }

    $writes = @(
        for ($i = 0; $i -lt $Cv.Count; $i++) {
            if ($PSCmdlet.ShouldProcess("CV $($Cv[$i])", "Write $($Value[$i])")) {
                $i
            }
        }
    )
}
if ($writes.Count -eq 0) {
    return
}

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

    foreach ($i in $writes) {
        # CV 1 is sent as 0; CVs above 256 put their two high bits into the instruction byte.
        $index = $Cv[$i] - 1
        $high = $index -shr 8
        $low = $index -band 0xFF

        # Not $value: names ignore case, and that is the -Value parameter.
        $byte = $Value[$i]

        # One "write byte" packet, 0111 11AA: the decoder stores the byte. Its window is 100 ms, which is 9 resets after the command; 1 s for CV 7 and CV 8, which is 126 (section 1, step 4).
        if ($Cv[$i] -eq 7 -or $Cv[$i] -eq 8) {
            $tail = 126
        } else {
            $tail = 9
        }

        $first = 0x7C -bor $high
        $check = $first -bxor $low -bxor $byte
        $acknowledged = Invoke-LokProgrammer -Session $session -Packet $first, $low, $byte, $check -Tail $tail

        # CV 7 and CV 8 keep their value, so there is nothing to check: Confirmed is $null.
        $confirmed = $null

        # One "verify byte" packet checks what was stored.
        # A write is acknowledged once the decoder has stored the value, which can be after the command packets, where the device does not listen (unknowns.md, section 3.6): Acknowledged can be false for a write that worked. Confirmed is the check.
        if ($Cv[$i] -ne 7 -and $Cv[$i] -ne 8) {
            $first = 0x74 -bor $high
            $check = $first -bxor $low -bxor $byte
            $confirmed = Invoke-LokProgrammer -Session $session -Packet $first, $low, $byte, $check -Tail 3
        }

        [pscustomobject] @{ CV = $Cv[$i]; Value = $byte; Acknowledged = $acknowledged; Confirmed = $confirmed }

        # CV 29 comes last: a failed write must not switch over to a half-written address.
        if ($PSCmdlet.ParameterSetName -eq 'Address' -and -not $confirmed) {
            Write-Warning "CV $($Cv[$i]) is not confirmed, so nothing after it was written. Get-DccDecoder.ps1 shows the address the decoder has now."
            break
        }
    }

    # Run-out: resets for at least 100 ms after the last window (step 5).
    Invoke-LokProgrammer -Session $session -Reset 13
} finally {
    # Off (step 6), however the write ended.
    try {
        Invoke-LokProgrammer -Session $session -Track Off
    } catch {
        Write-Warning "The track may still be on: $_"
    }

    Invoke-LokProgrammer -Session $session -Close
}
