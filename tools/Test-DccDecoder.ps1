<#
.SYNOPSIS
    Runs a locomotive through its paces on the main track: functions, forward, reverse.

.DESCRIPTION
    A showcase of Set-DccTrack.ps1 and Set-DccDecoder.ps1. It switches the track on, each function of -Function on and off, drives forward, stops, drives reverse, stops, and switches the track off. Each step lasts -Seconds and is printed as it starts.
    The track is off again however the test ends, also after Ctrl+C.

    -MeasureCurrent then searches for the lowest current limit on which the locomotive starts and runs, in steps of 10 mA, about a minute more. A binary search below -Current: for each limit, the track goes off for 2 s and on again, the locomotive drives for -Seconds, and its speed packet goes out again every 0,5 s. If the device switches the track off on an overcurrent at any time, the limit is too low. The direction changes with each try, but a try that trips does not move it, so the locomotive can creep along.

    The search is a showcase, not a measuring instrument. The result is the highest draw of a try's -Seconds, the start included, so the speed step matters. It rests on the device's own cut-off, whose timing is not known. Each limit is tried in one direction: if forward and reverse differ, the result mixes them, and a second run with twice the -Current tries the same limits the other way round. The device cannot see whether the locomotive moves: one that does not respond (a wrong address, a consist) passes on what its decoder draws at rest.

    Watch the locomotive, on rollers or a short track with the plug within reach: the command says what it sends, not what happens.
    Close the LokProgrammer software first: only one program can hold the port.

.PARAMETER MultiFunction
    The address of the locomotive's multi-function decoder, 1 to 10239.

.PARAMETER Function
    The functions to try, 0 to 28, one at a time; F0, usually the headlights, by default. -Function @() tries none.

.PARAMETER Speed
    The speed step for driving, 1 to 126; 40 by default.

.PARAMETER Seconds
    How long each step lasts; 3 by default.

.PARAMETER Current
    The track's current limit in mA, 0 to 1120 in steps of 10; 500 by default. The search of -MeasureCurrent starts below it.

.PARAMETER MeasureCurrent
    Searches for the lowest current limit after the test.

.OUTPUTS
    Nothing, or with -MeasureCurrent one object: MultiFunction, Speed and Current, the lowest limit in mA that did not trip.

.EXAMPLE
    ./Test-DccDecoder.ps1 -MultiFunction 3

.EXAMPLE
    ./Test-DccDecoder.ps1 -MultiFunction 1013 -Function 0, 1, 2 -Speed 30

.EXAMPLE
    ./Test-DccDecoder.ps1 -MultiFunction 3 -MeasureCurrent
#>
[CmdletBinding()]
param(
    [string] $Port = 'COM7',
    [Parameter(Mandatory)] [ValidateRange(1, 10239)] [int] $MultiFunction,
    [ValidateRange(0, 28)] [int[]] $Function = 0,
    [ValidateRange(1, 126)] [int] $Speed = 40,
    [ValidateRange(1, 60)] [int] $Seconds = 3,
    [ValidateRange(0, 1120)] [int] $Current = 500,
    [switch] $MeasureCurrent
)

$ErrorActionPreference = 'Stop'

# Checked here as well as in Set-DccTrack.ps1, so that a bad -Current opens no port: the limit goes in steps of 10 mA.
if ($Current % 10 -ne 0) {
    throw "The current goes in steps of 10 mA; not $Current."
}

# The two functions below drive with the script's own -Port, -MultiFunction, -Speed and -Seconds.

# Whether the locomotive drives on a limit: $false if the device switched the track off on an overcurrent.
function Test-DccCurrent {
    param([int] $Limit, [string] $Direction)

    Write-Information "Trying $Limit mA, $($Direction.ToLower())." -InformationAction Continue
    & $PSScriptRoot/Set-DccTrack.ps1 Off -Port $Port
    Start-Sleep -Seconds 2

    try {
        # The first packets may trip already.
        & $PSScriptRoot/Set-DccTrack.ps1 Main -Port $Port -Current $Limit

        # The speed packet goes out at once and then every 0,5 s, and each reply tells of a trip. The last one goes out right
        # before the track goes off, so a late trip is seen. A command takes about 0,3 s to open the port, so 0,2 s more make 0,5 s.
        foreach ($i in 0..(2 * $Seconds)) {
            if ($i -gt 0) {
                Start-Sleep -Milliseconds 200
            }

            & $PSScriptRoot/Set-DccDecoder.ps1 -Port $Port -MultiFunction $MultiFunction -Speed $Speed -Direction $Direction
        }
    } catch {
        # Only an overcurrent is a result; any other error ends the search.
        if ($_.Exception.Data['Status'] -band 0x08) {
            Write-Information '  Tripped.' -InformationAction Continue
            return $false
        }

        throw
    }

    Write-Information '  Ran.' -InformationAction Continue
    return $true
}

# The lowest limit the locomotive drives on, in mA: a binary search in steps of 10 below one it is known to drive on.
function Measure-DccCurrent {
    param([int] $Limit)

    # The highest limit known to trip, and the lowest known to drive: 0 mA trips at the first packet.
    $trips = 0
    $drives = $Limit
    $direction = 'Forward'

    while ($drives - $trips -gt 10) {
        $middle = $trips + 10 * [int] [Math]::Floor(($drives - $trips) / 20)

        if (Test-DccCurrent $middle $direction) {
            $drives = $middle
        } else {
            $trips = $middle
        }

        $direction = if ($direction -eq 'Forward') { 'Reverse' } else { 'Forward' }
    }

    return $drives
}

# The steps once the track is on: what is printed, and what Set-DccDecoder.ps1 is given.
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
        & $PSScriptRoot/Set-DccDecoder.ps1 -Port $Port -MultiFunction $MultiFunction @loco
        Start-Sleep -Seconds $Seconds
    }

    if ($MeasureCurrent) {
        # The test above ran on -Current, so the search starts below it.
        [pscustomobject] @{ MultiFunction = $MultiFunction; Speed = $Speed; Current = Measure-DccCurrent $Current }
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
