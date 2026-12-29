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

    -WhatIf and -Confirm are evaluated before the port opens: -WhatIf reports each CV or command; -Confirm prompts for each CV, or once for the command.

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
    ./Set-DccDecoder.ps1 -MultiFunction 3 -Speed 30 -Direction Reverse -Function 0, 1, 2

.EXAMPLE
    ./Set-DccDecoder.ps1 -Accessory 1 -Position Diverging

.EXAMPLE
    ./Set-DccDecoder.ps1 -Cv 3, 4 -Value 10, 12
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
function New-DccPacket {
    param([int] $Repeat, [int[]] $Bytes)

    $check = 0

    foreach ($byte in $Bytes) {
        $check = $check -bxor $byte
    }

    @{ Repeat = $Repeat; Packet = [byte[]] ($Bytes + $check) }
}

# A multi-function decoder's packets: its functions, if a list is given, then its speed, if there is one.
# 4 of each: F13 and up are asked for at least 3 times (RCN-212, section 2.3).
function New-DccMultiFunctionPacket {
    param([int] $Address, $Speed, [string] $Direction, $Function)

    # One byte for 1 to 127; above that, two bytes, the first C0 and the address's high bits (RCN-211, sections 1.2 and 3).
    if ($Address -le 127) {
        $to = @($Address)
    } else {
        $to = @((0xC0 -bor ($Address -shr 8)), ($Address -band 0xFF))
    }

    if ($null -ne $Function) {
        # Bit n is set if Fn is on.
        $on = 0

        foreach ($f in $Function) {
            $on = $on -bor (1 -shl $f)
        }

        # F0 to F4: 100D-DDDD, F0 in bit 4, F1 to F4 in bits 0 to 3.
        New-DccPacket 4 ($to + (0x80 -bor (($on -band 1) -shl 4) -bor (($on -shr 1) -band 0x0F)))
        # F5 to F8: 1011-DDDD. F9 to F12: 1010-DDDD. The lowest function in bit 0, here and below.
        New-DccPacket 4 ($to + (0xB0 -bor (($on -shr 5) -band 0x0F)))
        New-DccPacket 4 ($to + (0xA0 -bor (($on -shr 9) -band 0x0F)))
        # F13 to F20: DE, byte. F21 to F28: DF, byte.
        New-DccPacket 4 ($to + 0xDE + (($on -shr 13) -band 0xFF))
        New-DccPacket 4 ($to + 0xDF + (($on -shr 21) -band 0xFF))
    }

    if ($null -ne $Speed) {
        # 128 speed steps: 3F, then the direction in bit 7 (1 = forward) and 0 to stop, or the step plus 1: 1 is the emergency stop (RCN-212, section 2.2.2).
        $code = if ($Speed -eq 0) { 0 } else { $Speed + 1 }

        if ($Direction -eq 'Forward') {
            $code = $code -bor 0x80
        }

        New-DccPacket 4 ($to + 0x3F + $code)
    }
}

# An accessory decoder's packets: "activate", then "deactivate", 10AA-AAAA 1AAA-DAAR (RCN-213, section 2.1).
# "Deactivate" is last, so the device is left repeating it: a repeated "activate" can keep the drive powered.
function New-DccAccessoryPacket {
    param([int] $Address, [string] $Position)

    # User address 1 is DCC address 4; the last 4 user addresses are DCC 0 to 3. Byte 1 holds address bits 2 to 7; byte 2
    # holds bits 8 to 10, inverted, in bits 4 to 6, and bits 0 and 1 in bits 1 and 2. D = 1 activates; R = 1 is straight, 0 diverging.
    $dcc = ($Address + 3) % 2048
    $first = 0x80 -bor (($dcc -shr 2) -band 0x3F)
    $second = 0x80 -bor (((-bnot ($dcc -shr 8)) -band 7) -shl 4) -bor (($dcc -band 3) -shl 1) -bor [int] ($Position -eq 'Straight')

    New-DccPacket 28 ($first, ($second -bor 0x08))
    New-DccPacket 4 ($first, $second)
}

# Writes CVs on the programming track, each a hashtable of Cv and Value: a row for each. The caller switches the track off (step 6).
function Write-DccCv {
    param($Session, [hashtable[]] $Write)

    # Off for at least 1 s: the track may still be on from an earlier session (procedures.md, section 1, step 1).
    Invoke-LokProgrammer -Session $Session -Track Off
    Start-Sleep -Seconds 1

    # Setup (step 2): the programming track at 400 mA, as ESU's software sends it, and acknowledgement detection.
    Invoke-LokProgrammer -Session $Session -Track Programming -Current 400
    Invoke-LokProgrammer -Session $Session -Acknowledgement

    # Power-on resets (step 3), with the 3 that open the first command sequence.
    Invoke-LokProgrammer -Session $Session -Reset 28

    foreach ($entry in $Write) {
        # A write to CV 7 or CV 8 is a command: they keep their value, so there is nothing to verify, and Confirmed is $null.
        $isCommand = $entry.Cv -in 7, 8
        $confirmed = $null

        # CV 1 is sent as 0; CVs above 256 put their two high bits into the instruction byte.
        $high = ($entry.Cv - 1) -shr 8
        $low = ($entry.Cv - 1) -band 0xFF

        # "Write byte", 0111 11AA: the decoder stores the byte. Its window is 100 ms, 9 resets after the command; for CV 7 and CV 8 it is 1 s, 126 resets (step 4).
        $first = 0x7C -bor $high
        $packet = $first, $low, $entry.Value, ($first -bxor $low -bxor $entry.Value)
        $tail = if ($isCommand) { 126 } else { 9 }
        $acknowledged = Invoke-LokProgrammer -Session $Session -Packet $packet -Tail $tail

        # "Verify byte" checks what was stored. Acknowledged can be false for a write that worked: the decoder acknowledges once it
        # has stored the value, which can be after the command packets, where the device does not listen (unknowns.md, section 3.6).
        if (-not $isCommand) {
            $first = 0x74 -bor $high
            $packet = $first, $low, $entry.Value, ($first -bxor $low -bxor $entry.Value)
            $confirmed = Invoke-LokProgrammer -Session $Session -Packet $packet -Tail 3
        }

        [pscustomobject] @{ CV = $entry.Cv; Value = $entry.Value; Acknowledged = $acknowledged; Confirmed = $confirmed }
    }

    # Run-out: resets for at least 100 ms after the last window (step 5).
    Invoke-LokProgrammer -Session $Session -Reset 13
}

# What to send: main-track packets, or CVs to write. Checked and asked about before the port opens, so the track is never on while a question waits.
$packets = @()
$writes = @()

switch ($PSCmdlet.ParameterSetName) {
    'MultiFunction' {
        # What was not given stays $null, and is not sent.
        $step = $PSBoundParameters['Speed']
        $on = $PSBoundParameters['Function']

        if ($null -eq $step -and ($null -eq $on -or $PSBoundParameters.ContainsKey('Direction'))) {
            throw '-MultiFunction needs -Speed or -Function, and -Direction goes with -Speed.'
        }

        $what = @(
            if ($null -ne $step) { "speed step $step, $($Direction.ToLower())" }
            if ($null -ne $on) { "functions on: $(if ($on) { $on -join ', ' } else { 'none' })" }
        ) -join '; '

        if ($PSCmdlet.ShouldProcess("the multi-function decoder at address $MultiFunction", "Set $what")) {
            $packets = @(New-DccMultiFunctionPacket $MultiFunction $step $Direction $on)
        }
    }
    'Accessory' {
        if ($PSCmdlet.ShouldProcess("the accessory decoder at address $Accessory", "Set $($Position.ToLower())")) {
            $packets = @(New-DccAccessoryPacket $Accessory $Position)
        }
    }
    'Cv' {
        if ($Cv.Count -ne $Value.Count) {
            throw '-Cv and -Value need the same number of items: each CV gets its value.'
        }

        $writes = @(
            for ($i = 0; $i -lt $Cv.Count; $i++) {
                if ($PSCmdlet.ShouldProcess("CV $($Cv[$i])", "Write $($Value[$i])")) {
                    @{ Cv = $Cv[$i]; Value = $Value[$i] }
                }
            }
        )
    }
}

if (-not $packets -and -not $writes) {
    return
}

$session = Invoke-LokProgrammer -Port $Port
$done = $false
$warning = $null

try {
    if ($writes) {
        Write-DccCv $session $writes
    } else {
        # All in one call, so they go out back to back and the last one is left repeating.
        Invoke-LokProgrammer -Session $session -MainPacket $packets
    }

    $done = $true
} finally {
    # However it ended: the programming track goes off, and a switch drive does not stay powered.
    # Twice if need be: after a frame that went out only in part, the device takes the next one as its rest and answers neither.
    if ($writes) {
        foreach ($try in 1, 2) {
            try {
                Invoke-LokProgrammer -Session $session -Track Off
                $warning = $null
                break
            } catch {
                $warning = "The track may still be on: $_"
            }
        }
    } elseif ($PSCmdlet.ParameterSetName -eq 'Accessory' -and -not $done) {
        foreach ($try in 1, 2) {
            try {
                Invoke-LokProgrammer -Session $session -MainPacket $packets[-1]
                $warning = $null
                break
            } catch {
                # With the track off, or after an overcurrent, the drive has no power.
                if (($_.Exception.Data['Status'] -band 0x08) -or $_.Exception.Message -like 'The track is off.*') {
                    $warning = $null
                    break
                }

                $warning = "The switch may still be powered; Set-DccTrack.ps1 Off ends that. $_"
            }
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
