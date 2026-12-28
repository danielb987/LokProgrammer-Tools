<#
.SYNOPSIS
    Drives a multi-function decoder, sets an accessory decoder, or writes a decoder's CVs.

.DESCRIPTION
    DCC knows two kinds of decoder, each with addresses of its own (NMRA S-9.2.1, section 2.1): multi-function decoders, in locomotives and other vehicles, and accessory decoders, for switches (turnouts) and the like.

    -MultiFunction: sends the decoder its speed and direction, in 128 speed steps, its functions F0 to F28, or both. Each packet goes out 4 times, the speed packet last, so that the device goes on repeating it (protocol.md, section 6.5.3).
    A locomotive keeps its speed after the command ends. -Speed 0 stops it; Set-DccTrack.ps1 Off stops everything. Only the last packet repeats, so a command to another decoder ends the repeat for this one. It keeps its last speed, unless its decoder has a packet time-out set (CV 11).

    -Accessory: sends the decoder "activate" for -Position 28 times, about 200 ms, then "deactivate" 4 times (RCN-213, section 2.1). A switch drive gets power for that time only. If the command fails or is interrupted, "deactivate" goes out again at once.

    Both need the main track on (Set-DccTrack.ps1 Main): this command never switches it on.

    -Cv and -Value: write CVs on the programming track, to whatever decoder is on it. Each CV is written with RCN-216's direct-mode "write byte" packet, then checked with "verify byte". The sequence: procedures.md, section 1. Writing a CV: section 3. The track is off afterwards.
    CV 7 and CV 8 hold the decoder's version and maker and cannot be changed; a write to them is a command, and a write to CV 8 resets the decoder. RCN-216 gives them a 1 s window, and nothing reads back, so they are not verified.

    -WhatIf and -Confirm ask before the port opens: for each CV, or once for the command.

    Close the LokProgrammer software first: only one program can hold the port.
    Everything goes through Invoke-LokProgrammer.

.PARAMETER MultiFunction
    The address of a multi-function decoder, 1 to 10239. 1 to 127 goes out as a short address.

.PARAMETER Speed
    The speed step, 0 to 126; 0 stops. Without it, the speed stays as it is.

.PARAMETER Direction
    Forward, the default, or Reverse; goes with -Speed. A stopped decoder reads it too, as for the lights of F0.

.PARAMETER Function
    The functions that are on, 0 to 28; all others go off. F0 is usually the headlights. -Function @() switches all off. Without it, the functions stay as they are.

.PARAMETER Accessory
    The address of an accessory decoder's output, 1 to 2048, counted as in RCN-213's linear scheme. Some command stations number them differently (tools.md).

.PARAMETER Position
    Straight or Diverging.

.PARAMETER Cv
    The CVs to write, each 1 to 1024.

.PARAMETER Value
    The values, each 0 to 255: one for each CV of -Cv, in the same order.

.OUTPUTS
    With -Cv, one row per CV written: CV, Value, Acknowledged and Confirmed, which is true if the CV read back as written. Otherwise nothing.

.EXAMPLE
    ./Set-DccDecoder.ps1 -MultiFunction 3 -Speed 30 -Function 0

.EXAMPLE
    ./Set-DccDecoder.ps1 -MultiFunction 1234 -Speed 0 -Direction Reverse

.EXAMPLE
    ./Set-DccDecoder.ps1 -Accessory 1 -Position Diverging

.EXAMPLE
    ./Set-DccDecoder.ps1 -Cv 3, 4 -Value 10, 12

.EXAMPLE
    ./Set-DccDecoder.ps1 -Cv 29 -Value 6 -WhatIf

    Says what it would write, and opens no port. With -Confirm in its place, it asks before each CV.
#>
[CmdletBinding(SupportsShouldProcess, PositionalBinding = $false)]
param(
    [string] $Port = 'COM7',

    [Parameter(Mandatory, ParameterSetName = 'MultiFunction')] [ValidateRange(1, 10239)] [int] $MultiFunction,
    [Parameter(ParameterSetName = 'MultiFunction')] [ValidateRange(0, 126)] [int] $Speed,
    [Parameter(ParameterSetName = 'MultiFunction')] [ValidateSet('Forward', 'Reverse')] [string] $Direction = 'Forward',
    [Parameter(ParameterSetName = 'MultiFunction')] [ValidateRange(0, 28)] [int[]] $Function,

    [Parameter(Mandatory, ParameterSetName = 'Accessory')] [ValidateRange(1, 2048)] [int] $Accessory,
    [Parameter(Mandatory, ParameterSetName = 'Accessory')] [ValidateSet('Straight', 'Diverging')] [string] $Position,

    [Parameter(Mandatory, ParameterSetName = 'Cv')] [ValidateRange(1, 1024)] [int[]] $Cv,
    [Parameter(Mandatory, ParameterSetName = 'Cv')] [ValidateRange(0, 255)] [int[]] $Value
)

$ErrorActionPreference = 'Stop'

Import-Module $PSScriptRoot/../scripts/LokProgrammer.psm1 -Scope Local

# A main-track packet for -MainPacket: the bytes and their XOR (RCN-211, section 2).
function New-Packet {
    param([int] $Repeat, [int[]] $Bytes)

    $check = 0

    foreach ($byte in $Bytes) {
        $check = $check -bxor $byte
    }

    @{ Repeat = $Repeat; Packet = [byte[]] ($Bytes + $check) }
}

# What to send, all worked out and asked about before the port opens: the track is never on while a question waits.
$job = $PSCmdlet.ParameterSetName

if ($job -eq 'MultiFunction') {
    $setsSpeed = $PSBoundParameters.ContainsKey('Speed')
    $setsFunctions = $PSBoundParameters.ContainsKey('Function')

    if (-not $setsSpeed -and ($PSBoundParameters.ContainsKey('Direction') -or -not $setsFunctions)) {
        throw '-MultiFunction needs -Speed or -Function, and -Direction goes with -Speed.'
    }

    # One byte for 1 to 127; above that, two bytes, the first C0 and the address's high bits (RCN-211, sections 1.2 and 3).
    if ($MultiFunction -le 127) {
        $address = @($MultiFunction)
    } else {
        $address = @((0xC0 -bor ($MultiFunction -shr 8)), ($MultiFunction -band 0xFF))
    }

    # 4 of each packet: F13 and up are asked for at least 3 times (RCN-212, section 2.3).
    $packets = @(
        if ($setsFunctions) {
            # Bit n is set if Fn is on.
            $on = 0

            foreach ($f in $Function) {
                $on = $on -bor (1 -shl $f)
            }

            # F0 to F4: 100D-DDDD, F0 in bit 4, F1 to F4 in bits 0 to 3.
            New-Packet 4 ($address + (0x80 -bor (($on -band 1) -shl 4) -bor (($on -shr 1) -band 0x0F)))
            # F5 to F8: 1011-DDDD. F9 to F12: 1010-DDDD. The lowest function in bit 0, here and below.
            New-Packet 4 ($address + (0xB0 -bor (($on -shr 5) -band 0x0F)))
            New-Packet 4 ($address + (0xA0 -bor (($on -shr 9) -band 0x0F)))
            # F13 to F20: DE, byte. F21 to F28: DF, byte.
            New-Packet 4 ($address + 0xDE + (($on -shr 13) -band 0xFF))
            New-Packet 4 ($address + 0xDF + (($on -shr 21) -band 0xFF))
        }

        if ($setsSpeed) {
            # Speed, 128 steps: 3F, then the direction in bit 7 (1 = forward), 0 to stop, or the step plus 1: 1 is the emergency stop (RCN-212, section 2.2.2).
            $code = if ($Speed -eq 0) { 0 } else { $Speed + 1 }

            if ($Direction -eq 'Forward') {
                $code = $code -bor 0x80
            }

            New-Packet 4 ($address + 0x3F + $code)
        }
    )

    $what = @(
        if ($setsSpeed) { "speed step $Speed, $($Direction.ToLower())" }
        if ($setsFunctions) { "functions on: $(if ($Function) { $Function -join ', ' } else { 'none' })" }
    ) -join '; '

    if (-not $PSCmdlet.ShouldProcess("the multi-function decoder at address $MultiFunction", "Set $what")) {
        return
    }
} elseif ($job -eq 'Accessory') {
    # The accessory packet, 10AA-AAAA 1AAA-DAAR (RCN-213, section 2.1). User address 1 is DCC address 4; the last 4 user
    # addresses are DCC 0 to 3. Byte 1 holds address bits 2 to 7; byte 2 holds bits 8 to 10, inverted, in bits 4 to 6, and
    # bits 0 and 1 in bits 1 and 2. D = 1 activates; R = 1 is straight, 0 diverging.
    $dcc = ($Accessory + 3) % 2048
    $first = 0x80 -bor (($dcc -shr 2) -band 0x3F)
    $second = 0x80 -bor (((-bnot ($dcc -shr 8)) -band 7) -shl 4) -bor (($dcc -band 3) -shl 1) -bor [int] ($Position -eq 'Straight')

    # "Deactivate" last, so the device is left repeating it: a repeated "activate" can keep the drive powered.
    $deactivate = New-Packet 4 ($first, $second)
    $packets = (New-Packet 28 ($first, ($second -bor 0x08))), $deactivate

    if (-not $PSCmdlet.ShouldProcess("the accessory decoder at address $Accessory", "Set $($Position.ToLower())")) {
        return
    }
} else {
    if ($Cv.Count -ne $Value.Count) {
        throw '-Cv and -Value need the same number of items: each CV gets its value.'
    }

    # The positions in -Cv of the writes to carry out: all of them without -WhatIf and -Confirm.
    $writes = @(
        for ($i = 0; $i -lt $Cv.Count; $i++) {
            if ($PSCmdlet.ShouldProcess("CV $($Cv[$i])", "Write $($Value[$i])")) {
                $i
            }
        }
    )

    if ($writes.Count -eq 0) {
        return
    }
}

$session = Invoke-LokProgrammer -Port $Port
$done = $false

try {
    if ($job -eq 'Cv') {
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
        }

        # Run-out: resets for at least 100 ms after the last window (step 5).
        Invoke-LokProgrammer -Session $session -Reset 13
    } else {
        # All in one call, so they go out back to back and the last one is left repeating.
        Invoke-LokProgrammer -Session $session -MainPacket $packets
    }

    $done = $true
} finally {
    $warning = $null

    if ($job -eq 'Cv') {
        # Off (step 6), however the write ended.
        try {
            Invoke-LokProgrammer -Session $session -Track Off
        } catch {
            $warning = "The track may still be on: $_"
        }
    } elseif ($job -eq 'Accessory' -and -not $done) {
        # "Deactivate" at once: -MainPacket writes the frame before it reads any reply, so replies left over from the failed or interrupted call cannot hold it back.
        $problem = $null

        try {
            Invoke-LokProgrammer -Session $session -MainPacket $deactivate
        } catch {
            $problem = $_
        }

        # Only a reply to its own frame carries a status. Otherwise a left-over reply may have come back in its place: a new session discards what is waiting, and leaves the track as it is. Send "deactivate" again there, to know.
        if ($problem -and -not $problem.Exception.Data.Contains('Status')) {
            $problem = $null

            try {
                Invoke-LokProgrammer -Session $session -Close
                $session = Invoke-LokProgrammer -Port $Port
                Invoke-LokProgrammer -Session $session -MainPacket $deactivate
            } catch {
                $problem = $_
            }
        }

        # With the track off, or after an overcurrent, the drive has no power.
        if ($problem -and -not (($problem.Exception.Data['Status'] -band 0x08) -or ($problem.Exception.Message -like 'The track is off.*'))) {
            $warning = "The switch may still be powered; Set-DccTrack.ps1 Off ends that. $problem"
        }
    }

    Invoke-LokProgrammer -Session $session -Close

    # Warned last: after Ctrl+C, output can end this block early.
    if ($warning) {
        Write-Warning $warning
    }
}
