<#
.SYNOPSIS
    Finds the lowest current limit on which a locomotive starts and runs.

.DESCRIPTION
    A showcase, not a measuring instrument. A binary search over the main track's current limit, in steps of 10 mA: for each limit, the track goes off for 2 s and on again, the locomotive drives for -Seconds, and its speed packet goes out again every 0,5 s. If the device switches the track off on an overcurrent at any time, the limit is too low. The direction changes with each try, but a try that trips does not move it, so the locomotive can creep along: use rollers, or leave room both ways.

    The result is the highest draw of a try's -Seconds, the start included, so the speed step matters. It rests on the device's own cut-off, whose timing is not known. Each limit is tried in one direction, and the direction alternates: if forward and reverse differ, the result mixes them, and a second run with -Maximum 500 tries the limits below 500 mA the other way round. It compares locomotives; it does not measure them exactly.
    The device cannot see whether the locomotive moves: watch it. One that does not respond (a wrong address, a consist) passes on what its decoder draws at rest.

    About 8 tries, 7 s each. The track is off again however the search ends, also after Ctrl+C.
    Close the LokProgrammer software first: only one program can hold the port.

.PARAMETER Address
    The locomotive's address, 1 to 10239.

.PARAMETER Speed
    The speed step, 1 to 126; 40 by default.

.PARAMETER Seconds
    How long each try drives; 2 by default.

.PARAMETER Maximum
    The highest limit tried, 10 to 1120 in steps of 10; 1000 by default. It is tried first.

.OUTPUTS
    One object: Address, Speed and Current, the lowest limit in mA that did not trip. Nothing if even -Maximum trips.

.EXAMPLE
    ./Measure-DccCurrent.ps1 -Address 3
#>
[CmdletBinding()]
param(
    [string] $Port = 'COM7',
    [Parameter(Mandatory)] [ValidateRange(1, 10239)] [int] $Address,
    [ValidateRange(1, 126)] [int] $Speed = 40,
    [ValidateRange(1, 60)] [int] $Seconds = 2,
    [ValidateRange(10, 1120)] [int] $Maximum = 1000
)

$ErrorActionPreference = 'Stop'

# Checked before the port opens.
if ($Maximum % 10 -ne 0) {
    throw "The current goes in steps of 10 mA; not $Maximum."
}

# Each try sends its speed packet at once and then every 0,5 s for -Seconds.
$repeats = 2 * $Seconds

# The try before the first went in reverse, so the first goes forward.
$forward = $false

# Whether the locomotive drives on a limit: $false if the device switched the track off on an overcurrent.
function Test-Limit {
    param([int] $Limit)

    # The direction turns with each try.
    $script:forward = -not $script:forward
    $direction = if ($script:forward) { 'Forward' } else { 'Reverse' }

    Write-Information "Trying $Limit mA, $($direction.ToLower())." -InformationAction Continue
    & $PSScriptRoot/Set-LokTrack.ps1 Off -Port $Port
    Start-Sleep -Seconds 2

    try {
        # The first packets may trip already.
        & $PSScriptRoot/Set-LokTrack.ps1 Main -Port $Port -Current $Limit

        # The reply to each speed packet tells of a trip. The last one goes out right before the track goes off, so a late
        # trip is seen. A command takes about 0,3 s to open the port, so 0,2 s more make 0,5 s.
        foreach ($i in 0..$repeats) {
            if ($i -gt 0) {
                Start-Sleep -Milliseconds 200
            }

            & $PSScriptRoot/Set-DccLoco.ps1 -Port $Port -Address $Address -Speed $Speed -Direction $direction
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

try {
    if (-not (Test-Limit $Maximum)) {
        Write-Warning "Even $Maximum mA trips, so no lower limit was tried. Check the locomotive and the track."
        return
    }

    # The highest limit known to trip, and the lowest known to drive: 0 mA trips at the first packet.
    $trips = 0
    $drives = $Maximum

    while ($drives - $trips -gt 10) {
        $limit = $trips + 10 * [int] [Math]::Floor(($drives - $trips) / 20)

        if (Test-Limit $limit) {
            $drives = $limit
        } else {
            $trips = $limit
        }
    }

    [pscustomobject] @{ Address = $Address; Speed = $Speed; Current = $drives }
} finally {
    # Off first, then said: the track must not stay on, however the search ends.
    try {
        & $PSScriptRoot/Set-LokTrack.ps1 Off -Port $Port
    } catch {
        Write-Warning "The track may still be on: $_"
    }
}
