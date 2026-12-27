<#
.SYNOPSIS
    Runs a locomotive through its paces on the main track: functions, forward, reverse.

.DESCRIPTION
    A showcase of Set-DccTrack.ps1 and Set-DccLoco.ps1. It switches the track on, each function of -Function on and off, drives forward, stops, drives reverse, stops, and switches the track off. Each step lasts -Seconds and is printed as it starts.
    The track is off again however the test ends, also after Ctrl+C.

    Watch the locomotive, on rollers or a short track with the plug within reach: the command says what it sends, not what happens.
    Close the LokProgrammer software first: only one program can hold the port.

.PARAMETER Address
    The locomotive's address, 1 to 10239.

.PARAMETER Function
    The functions to try, 0 to 28, one at a time; F0, usually the headlights, by default. -Function @() tries none.

.PARAMETER Speed
    The speed step for driving, 1 to 126; 40 by default.

.PARAMETER Seconds
    How long each step lasts; 3 by default.

.PARAMETER Current
    The track's current limit in mA, 0 to 1120 in steps of 10; 500 by default.

.EXAMPLE
    ./Test-DccLoco.ps1 -Address 3

.EXAMPLE
    ./Test-DccLoco.ps1 -Address 1013 -Function 0, 1, 2 -Speed 30
#>
[CmdletBinding()]
param(
    [string] $Port = 'COM7',
    [Parameter(Mandatory)] [ValidateRange(1, 10239)] [int] $Address,
    [ValidateRange(0, 28)] [int[]] $Function = 0,
    [ValidateRange(1, 126)] [int] $Speed = 40,
    [ValidateRange(1, 60)] [int] $Seconds = 3,
    [ValidateRange(0, 1120)] [int] $Current = 500
)

$ErrorActionPreference = 'Stop'

# Checked here as well as in Set-DccTrack.ps1, so that a bad -Current opens no port: the limit goes in steps of 10 mA.
if ($Current % 10 -ne 0) {
    throw "The current goes in steps of 10 mA; not $Current."
}

# The steps once the track is on: what is printed, and what Set-DccLoco.ps1 is given.
$steps = @(
    foreach ($number in $Function) {
        @{ Text = "F$number on."; Loco = @{ Speed = 0; Function = $number } }
        @{ Text = "F$number off."; Loco = @{ Speed = 0; Function = @() } }
    }

    foreach ($direction in 'Forward', 'Reverse') {
        @{ Text = "$direction, speed step $Speed."; Loco = @{ Speed = $Speed; Direction = $direction } }
        @{ Text = 'Stop.'; Loco = @{ Speed = 0; Direction = $direction } }
    }
)

try {
    Write-Information "Track on, limit $Current mA." -InformationAction Continue
    & $PSScriptRoot/Set-DccTrack.ps1 Main -Port $Port -Current $Current
    Start-Sleep -Seconds $Seconds

    foreach ($step in $steps) {
        Write-Information $step.Text -InformationAction Continue
        $loco = $step.Loco
        & $PSScriptRoot/Set-DccLoco.ps1 -Port $Port -Address $Address @loco
        Start-Sleep -Seconds $Seconds
    }
} finally {
    # Off first, then said: the track must not stay on, however the test ends.
    try {
        & $PSScriptRoot/Set-DccTrack.ps1 Off -Port $Port
        Write-Information 'Track off.' -InformationAction Continue
    } catch {
        Write-Warning "The track may still be on: $_"
    }
}
