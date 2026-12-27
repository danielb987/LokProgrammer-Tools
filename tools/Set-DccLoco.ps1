<#
.SYNOPSIS
    Drives a locomotive on the main track of an ESU LokProgrammer.

.DESCRIPTION
    Sends a locomotive its speed and direction, in 128 speed steps, and with -Function also its functions F0 to F28: those listed on, all others off. Each packet goes out 4 times, the speed packet last, so that the device goes on repeating it (protocol.md, section 6.5.3).

    The track has to be on (Set-DccTrack.ps1 Main): this command never switches it on.

    The locomotive keeps its speed after the command ends. -Speed 0 stops it; Set-DccTrack.ps1 Off stops everything.
    Only the last packet repeats, so a command to a switch or to another locomotive ends the repeat for this one. It keeps its last speed, unless its decoder has a packet time-out set (CV 11).

    Close the LokProgrammer software first: only one program can hold the port.
    Everything goes through Invoke-LokProgrammer.

.PARAMETER Address
    The locomotive's address, 1 to 10239. 1 to 127 goes out as a short address.

.PARAMETER Speed
    The speed step, 0 to 126; 0 stops.

.PARAMETER Direction
    Forward, the default, or Reverse. A stopped decoder reads it too, as for the lights of F0.

.PARAMETER Function
    The functions that are on, 0 to 28: F0 is usually the headlights. -Function @() switches all off. Without it, the functions stay as they are.

.EXAMPLE
    ./Set-DccLoco.ps1 -Address 3 -Speed 30 -Function 0

.EXAMPLE
    ./Set-DccLoco.ps1 -Address 1234 -Speed 0 -Direction Reverse

.EXAMPLE
    ./Set-DccLoco.ps1 -Address 3 -Speed 0 -Function 0, 4, 8
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string] $Port = 'COM7',
    [Parameter(Mandatory)] [ValidateRange(1, 10239)] [int] $Address,
    [Parameter(Mandatory)] [ValidateRange(0, 126)] [int] $Speed,
    [ValidateSet('Forward', 'Reverse')] [string] $Direction = 'Forward',
    [ValidateRange(0, 28)] [int[]] $Function
)

$ErrorActionPreference = 'Stop'

Import-Module $PSScriptRoot/../scripts/LokProgrammer.psm1 -Scope Local

# One byte for 1 to 127; above that, two bytes, the first C0 and the address's high bits (RCN-211, sections 1.2 and 3).
if ($Address -le 127) {
    $addressBytes = @($Address)
} else {
    $addressBytes = @((0xC0 -bor ($Address -shr 8)), ($Address -band 0xFF))
}

# The instructions, the functions first (RCN-212, sections 2.2.2 and 2.3).
$instructions = @(
    if ($PSBoundParameters.ContainsKey('Function')) {
        # Bit n is set if Fn is on.
        $on = 0

        foreach ($f in $Function) {
            $on = $on -bor (1 -shl $f)
        }

        # F0 to F4: 100D-DDDD, F0 in bit 4, F1 to F4 in bits 0 to 3.
        , @(0x80 -bor (($on -band 1) -shl 4) -bor (($on -shr 1) -band 0x0F))
        # F5 to F8: 1011-DDDD. F9 to F12: 1010-DDDD. The lowest function in bit 0, here and below.
        , @(0xB0 -bor (($on -shr 5) -band 0x0F))
        , @(0xA0 -bor (($on -shr 9) -band 0x0F))
        # F13 to F20: DE, byte. F21 to F28: DF, byte.
        , @(0xDE, (($on -shr 13) -band 0xFF))
        , @(0xDF, (($on -shr 21) -band 0xFF))
    }

    # Speed, 128 steps: 3F, then the direction in bit 7 (1 = forward), 0 to stop, or the step plus 1: 1 is the emergency stop.
    $code = if ($Speed -eq 0) { 0 } else { $Speed + 1 }

    if ($Direction -eq 'Forward') {
        $code = $code -bor 0x80
    }

    , @(0x3F, $code)
)

# Address, instruction, and the XOR of both (RCN-211, section 2). 4 of each: F13 and up are asked for at least 3 times (RCN-212, section 2.3).
$packets = foreach ($instruction in $instructions) {
    $packet = @($addressBytes) + $instruction
    $check = 0

    foreach ($byte in $packet) {
        $check = $check -bxor $byte
    }

    @{ Repeat = 4; Packet = [byte[]] (@($packet) + $check) }
}

$session = Invoke-LokProgrammer -Port $Port

try {
    # All in one call, so they go out back to back and the speed packet is left repeating.
    Invoke-LokProgrammer -Session $session -MainPacket $packets
} finally {
    Invoke-LokProgrammer -Session $session -Close
}
