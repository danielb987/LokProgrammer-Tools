<#
.SYNOPSIS
    Switches the main track of an ESU LokProgrammer on or off.

.DESCRIPTION
    Main switches the track off, waits 1 s, switches it on with the current limit -Current and sends 20 idle packets, since the rails carry nothing before the first packet. If that fails, it switches the track off again. Main on a running track interrupts it for that second.

    Off switches the track off, whatever was on it. This is how to stop everything.

    The track stays as it is when the command ends, and the device keeps repeating the last packet.
    Close the LokProgrammer software first: only one program can hold the port.
    Everything goes through Invoke-LokProgrammer.

.PARAMETER Track
    Main or Off.

.PARAMETER Current
    With Main: the current limit in mA, 0 to 1120 in steps of 10, 500 by default. Above it, the device switches the track off.

.EXAMPLE
    ./Set-DccTrack.ps1 Main

.EXAMPLE
    ./Set-DccTrack.ps1 Main -Current 800 -Port COM7

.EXAMPLE
    ./Set-DccTrack.ps1 Off
#>
[CmdletBinding()]
param(
    [string] $Port = 'COM7',
    [Parameter(Mandatory, Position = 0)] [ValidateSet('Main', 'Off')] [string] $Track,
    [ValidateRange(0, 1120)] [int] $Current = 500
)

$ErrorActionPreference = 'Stop'

Import-Module $PSScriptRoot/../scripts/LokProgrammer.psm1 -Scope Local

# Checked before the port opens: a bad -Current found only after "off" would already have stopped a running track.
if ($Track -eq 'Off' -and $PSBoundParameters.ContainsKey('Current')) {
    throw 'Off takes no current.'
}

if ($Current % 10 -ne 0) {
    throw "The current goes in steps of 10 mA; not $Current."
}

$session = Invoke-LokProgrammer -Port $Port
$on = $false
$warning = $null

try {
    # Off first, also for Main: while the track is on, the device refuses to change its mode or current (protocol.md, section 6.3.3).
    Invoke-LokProgrammer -Session $session -Track Off

    if ($Track -eq 'Main') {
        # Off for at least 1 s, as before a service-mode session (procedures.md, section 1).
        Start-Sleep -Seconds 1
        Invoke-LokProgrammer -Session $session -Track Main -Current $Current

        # The rails stay at 0 V until the first packet (protocol.md, section 6.5.3): 20 idle packets (RCN-211, section 4.2).
        Invoke-LokProgrammer -Session $session -MainPacket @{ Repeat = 20; Packet = 0xFF, 0x00, 0xFF }
        $on = $true
    }
} finally {
    # Switching on failed or was interrupted, as by an overcurrent at the first packet: off again.
    # Twice if need be: after a frame that went out only in part, the device takes the next one as its rest and answers neither.
    if ($Track -eq 'Main' -and -not $on) {
        foreach ($try in 1, 2) {
            try {
                Invoke-LokProgrammer -Session $session -Track Off
                $warning = $null
                break
            } catch {
                $warning = "The track may still be on: $_"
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
