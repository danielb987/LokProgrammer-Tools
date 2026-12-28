<#
.SYNOPSIS
    Sets a switch (turnout) on the main track of an ESU LokProgrammer.

.DESCRIPTION
    Sends the accessory decoder at -Address "activate" for -Position 28 times, about 200 ms, then "deactivate" 4 times (RCN-213, section 2.1). The switch drive gets power for that time only. If the command fails or is interrupted, "deactivate" goes out again at once.

    The track has to be on (Set-LokTrack.ps1 Main): this command never switches it on.
    Switch addresses count as in RCN-213's linear scheme, 1 to 2048. Some command stations number them differently (tools.md).

    Close the LokProgrammer software first: only one program can hold the port.
    Everything goes through Invoke-LokProgrammer.

.PARAMETER Address
    The switch's address, 1 to 2048.

.PARAMETER Position
    Straight or Diverging.

.EXAMPLE
    ./Set-DccSwitch.ps1 -Address 1 -Position Diverging
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string] $Port = 'COM7',
    [Parameter(Mandatory)] [ValidateRange(1, 2048)] [int] $Address,
    [Parameter(Mandatory)] [ValidateSet('Straight', 'Diverging')] [string] $Position
)

$ErrorActionPreference = 'Stop'

Import-Module $PSScriptRoot/../scripts/LokProgrammer.psm1 -Scope Local

# The accessory packet, 10AA-AAAA 1AAA-DAAR (RCN-213, section 2.1). User address 1 is DCC address 4; the last 4 user
# addresses are DCC 0 to 3. Byte 1 holds address bits 2 to 7; byte 2 holds bits 8 to 10, inverted, in bits 4 to 6, and
# bits 0 and 1 in bits 1 and 2. D = 1 activates; R = 1 is straight, 0 diverging.
$dcc = ($Address + 3) % 2048
$first = 0x80 -bor (($dcc -shr 2) -band 0x3F)
$second = 0x80 -bor (((-bnot ($dcc -shr 8)) -band 7) -shl 4) -bor (($dcc -band 3) -shl 1) -bor [int] ($Position -eq 'Straight')

$activate = @{ Repeat = 28; Packet = [byte[]] ($first, ($second -bor 0x08), ($first -bxor ($second -bor 0x08))) }
$deactivate = @{ Repeat = 4; Packet = [byte[]] ($first, $second, ($first -bxor $second)) }

$session = Invoke-LokProgrammer -Port $Port
$done = $false

try {
    # In one call, so the device is left repeating "deactivate": a repeated "activate" can keep the drive powered.
    Invoke-LokProgrammer -Session $session -MainPacket $activate, $deactivate
    $done = $true
} finally {
    $warning = $null

    if (-not $done) {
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
            $warning = "The switch may still be powered; Set-LokTrack.ps1 Off ends that. $problem"
        }
    }

    Invoke-LokProgrammer -Session $session -Close

    # Warned last: after Ctrl+C, output can end this block early.
    if ($warning) {
        Write-Warning $warning
    }
}
