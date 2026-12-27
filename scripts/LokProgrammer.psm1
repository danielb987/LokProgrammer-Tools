# The LokProgrammer routines as a module, one file each:
#
#     Import-Module .\scripts\LokProgrammer.psm1
#
# After editing a routine, load it again with Import-Module -Force: PowerShell keeps a loaded module as it was.

# An error stops the routine it happens in, wherever it is called from.
# A module does not take this setting from its caller, and PowerShell's default prints an error of a .NET method and goes on: Receive-LokFrame would wait for its byte forever.
$ErrorActionPreference = 'Stop'

# Physical layer.
. $PSScriptRoot/Connect-LokPort.ps1
. $PSScriptRoot/Disconnect-LokPort.ps1

# Data link layer.
. $PSScriptRoot/Send-LokFrame.ps1
. $PSScriptRoot/Receive-LokFrame.ps1
. $PSScriptRoot/Clear-LokFrame.ps1

# Application layer.
. $PSScriptRoot/Get-LokDevice.ps1
. $PSScriptRoot/Set-LokDevice.ps1
. $PSScriptRoot/Write-LokPacket.ps1

# The one entry point.
. $PSScriptRoot/Invoke-LokProgrammer.ps1

Export-ModuleMember -Function *-Lok*
