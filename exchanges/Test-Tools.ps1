<#
.SYNOPSIS
    Tests the tools against a simulated LokProgrammer and decoder. Needs no LokProgrammer.

.DESCRIPTION
    The exchange files (Test-Reference.ps1) check every byte of short jobs; a backup of 256 CVs would be unreadable
    that way. This script runs the tools against a stand-in that behaves as protocol.md says, with a decoder on its
    tracks: it keeps the track's state, answers service-mode packets from a CV memory, records what goes out on the
    main track, and fails on anything it does not know. What it cannot show is how a real device and decoder behave.

    The tools are run with -Port TEST; a test that opens any other port fails, so no test can reach a real device.
    Start-Sleep does nothing here: the simulator needs no time.

.OUTPUTS
    One line per check. Exit code 1 if any failed.

.EXAMPLE
    .\exchanges\Test-Tools.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

# The module as it was imported at the prompt, if it was: this script loads it anew and removes it, so it is put back at the end.
$imported = (Get-Command Invoke-LokProgrammer -ErrorAction Ignore).Module

Import-Module $PSScriptRoot/../scripts/LokProgrammer.psm1 -Force

# The stand-in: the device with its track and a decoder, and one port per opening. In C#, as in Test-Reference.ps1.
if (-not ('LokSimDevice' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Threading;

public class LokSimDevice
{
    // The decoder: CV 1 to 256, and pages of CV 257 to 512 behind CV 31 and 32.
    public Dictionary<int, byte> Cv = new Dictionary<int, byte>();
    public Dictionary<string, Dictionary<int, byte>> Pages = new Dictionary<string, Dictionary<int, byte>>();
    public HashSet<int> ReadOnly = new HashSet<int>();    // a write leaves them as they are
    public HashSet<int> Silent = new HashSet<int>();      // they never answer
    public bool Present = true;                           // false: nothing on either track
    public bool Cv1ClearsLong;                            // writing CV 1 clears CV 29 bit 5
    public List<string> Writes = new List<string>();      // every write: "3=10", paged "16/0:300=1"
    Dictionary<int, byte> factory;

    // The track.
    public int Mode;                  // 0 off, 1 main, 2 programming
    public int Limit;                 // mA
    public bool Tripped;              // overcurrent
    public bool AckDetection;
    public int IdleLoad = 10;         // mA a decoder at rest draws: only a limit of 0 trips
    public int MotorLoad = 10;        // mA while a speed step drives it
    public int TripAfter;             // packet frames carried above the limit before the trip
    bool packetSent, moving;
    int overloaded;

    // The record.
    public List<string> Sent = new List<string>();        // each main-track frame: repeat count and packet
    public string Repeating;                              // the main-track packet left on the track
    public string Fault;                                  // the first thing no tool should do
    public int Opens;

    // For interruption tests: at this main-track frame, counted from 1, or at the first command for this CV, Write
    // waits for Release.
    public int HoldAt;
    public int HoldCv;
    bool hold;
    public ManualResetEvent Held = new ManualResetEvent(false);
    public ManualResetEvent Release = new ManualResetEvent(false);

    // Frames written; from UnplugAfter on, writing fails, as when the cable comes out.
    public int Frames;
    public int UnplugAfter = -1;

    // Time, moved on by the Start-Sleep stand-in: the tools keep the track off at least 1 s before switching it on.
    public int Clock;
    int offAt = -100000;
    public void Advance(int ms) { Clock += ms; }
    public static LokSimDevice Current;

    LokSimPort port;
    public bool PortOpen { get { return port != null && !port.Closed; } }

    public LokSimDevice()
    {
        for (int n = 1; n <= 256; n++) { Cv[n] = (byte)(n * 7 % 251); }

        Cv[1] = 3; Cv[7] = 105; Cv[8] = 151; Cv[15] = 0; Cv[16] = 0; Cv[17] = 195; Cv[18] = 232; Cv[19] = 0; Cv[20] = 0;
        Cv[29] = 14; Cv[31] = 16; Cv[32] = 0;

        for (int page = 0; page <= 1; page++)
        {
            Dictionary<int, byte> cvs = new Dictionary<int, byte>();

            for (int n = 257; n <= 512; n++) { cvs[n] = (byte)((n + page * 3) % 253); }

            Pages["16/" + page] = cvs;
        }

        factory = new Dictionary<int, byte>(Cv);
    }

    // One opening at a time, as a serial port allows.
    public LokSimPort Open()
    {
        if (PortOpen) { Report("the port was opened while it was open"); }
        Opens++;
        port = new LokSimPort(this);
        return port;
    }

    public void Report(string problem)
    {
        // Empty as well as null: PowerShell stores a $null as an empty string, and a cleared Fault must record again.
        if (String.IsNullOrEmpty(Fault)) { Fault = problem; }
        throw new InvalidOperationException(problem);
    }

    public static string Hex(byte[] bytes) { return BitConverter.ToString(bytes).Replace('-', ' '); }

    // Carries out one frame's payload; returns the reply's: status, result, data (protocol.md, section 6).
    public byte[] Execute(byte[] p)
    {
        if (p.Length == 0) { Report("an empty frame"); }

        switch (p[0])
        {
            case 0x02: return Query(p);
            case 0x10: return Track(p);
            case 0x14: return Detection(p);
            case 0x34: return Packet(p);
            default: Report("command " + p[0].ToString("X2") + " is not simulated"); return null;
        }
    }

    // After a frame's reply is queued: the hold for interruption tests.
    public void AfterExecute()
    {
        if (HoldAt > 0 && Sent.Count == HoldAt) { HoldAt = 0; hold = true; }

        if (hold)
        {
            hold = false;
            Held.Set();
            Release.WaitOne(20000);
        }
    }

    // Section 6.2. Bit 04 is clear on an empty main track (unknowns.md, section 2.1). 0D has not been seen: it is
    // here so that a test finds code that compares the whole byte instead of its bits.
    byte Status()
    {
        if (Mode == 0) { return 0x05; }
        if (Tripped) { return (byte)(Present ? 0x0D : 0x09); }
        if (Mode == 1 && !Present) { return (byte)(packetSent ? 0x03 : 0x01); }
        return (byte)(packetSent ? 0x07 : 0x05);
    }

    byte[] Reply(byte result) { return new byte[] { Status(), result }; }

    byte[] Query(byte[] p)
    {
        if (p.Length != 2 || p[1] > 8) { return Reply(0x03); }

        return new byte[] { Status(), 0x00, (byte)(p[1] == 0 ? 0x97 : 0x00), 0x00, 0x00, 0x00 };
    }

    // Section 6.3.3.
    byte[] Track(byte[] p)
    {
        if (p.Length != 5) { return Reply(0x03); }

        if (p[1] == 0 && p[2] == 0 && p[3] == 0 && p[4] == 0)
        {
            Mode = 0; Tripped = false; AckDetection = false; packetSent = false; moving = false; overloaded = 0; Repeating = null;
            offAt = Clock;
            return Reply(0x00);
        }

        if ((p[1] != 1 && p[1] != 2) || p[2] != 0 || p[4] != 0x19) { Report("an unknown 10: " + Hex(p)); }
        if (Mode != 0) { return Reply(0x04); }
        if (Clock - offAt < 1000) { Report("the track went on less than 1 s after off"); }
        if (p[3] > (p[1] == 1 ? 112 : 40)) { return Reply(0x03); }

        Mode = p[1]; Limit = p[3] * 10;
        return Reply(0x00);
    }

    // Section 6.3.4.
    byte[] Detection(byte[] p)
    {
        if (Hex(p) != "14 01 0C 05") { Report("an unknown 14: " + Hex(p)); }
        AckDetection = true;
        return Reply(0x00);
    }

    // Section 6.5.
    byte[] Packet(byte[] p)
    {
        if (p.Length < 10) { Report("a 34 without a packet: " + Hex(p)); }

        byte mode = p[4];

        if ((mode != 1 && mode != 2) || p[1] != 0x3A || p[2] != (mode == 1 ? 0x74 : 0x64) || p[3] != (mode == 1 ? 0x14 : 0x12))
        {
            Report("unknown 34 settings: " + Hex(p));
        }

        byte[] packet = new byte[p.Length - 7];
        Array.Copy(p, 7, packet, 0, packet.Length);

        byte check = 0;
        foreach (byte b in packet) { check ^= b; }
        if (check != 0) { Report("a packet with a wrong checksum: " + Hex(packet)); }
        if (p[5] == 0) { Report("a packet with repeat count 0"); }

        if (Mode == 0 || Tripped) { return Refused(p[6]); }
        if (Mode != mode) { Report(mode == 2 ? "a service-mode packet on the main track" : "a main-track packet on the programming track"); }

        return mode == 1 ? Main(p[5], p[6], packet) : Service(p[6], packet);
    }

    byte[] Refused(byte window)
    {
        return window == 0 ? Reply(0x04) : new byte[] { Status(), 0x04, 0x00 };
    }

    byte[] Main(byte repeat, byte window, byte[] packet)
    {
        // The load: a decoder at rest, or driving after a speed packet with a step (2 to 127, RCN-212).
        int at = packet[0] >= 0xC0 && packet[0] <= 0xE7 ? 2 : 1;

        if (packet[0] != 0xFF && (packet[0] < 0x80 || packet[0] >= 0xC0) && packet.Length > at + 2 && packet[at] == 0x3F)
        {
            moving = (packet[at + 1] & 0x7F) >= 2;
        }

        if (Limit < (moving ? MotorLoad : IdleLoad))
        {
            if (overloaded >= TripAfter) { Tripped = true; Repeating = null; return Refused(window); }
            overloaded++;
        }

        packetSent = true;
        Sent.Add(repeat + " " + Hex(packet));
        Repeating = Hex(packet);
        return window == 0 ? Reply(0x00) : new byte[] { Status(), 0x00, 0x00 };
    }

    byte[] Service(byte window, byte[] packet)
    {
        packetSent = true;
        bool ack = false;

        if (packet.Length == 4 && (packet[0] & 0xF0) == 0x70) { ack = Command(packet); }
        else if (Hex(packet) != "00 00 00") { Report("a service-mode packet that is not simulated: " + Hex(packet)); }

        if (window == 0) { return Reply(0x00); }
        return new byte[] { Status(), 0x00, (byte)(ack && AckDetection ? 0x06 : 0x00) };
    }

    // A direct-mode command, 0111 CCAA: verify byte (01), verify bit (10) or write byte (11).
    bool Command(byte[] packet)
    {
        int kind = (packet[0] >> 2) & 3;
        int cv = (((packet[0] & 3) << 8) | packet[1]) + 1;
        byte data = packet[2];

        if (HoldCv == cv) { HoldCv = 0; hold = true; }

        if (!Present) { return false; }

        // The lock, CV 15 and 16: while they differ, only writing CV 15 gets through.
        if (Cv[15] != Cv[16] && !(kind == 3 && cv == 15)) { return false; }

        Dictionary<int, byte> store;
        int index;

        if (!Find(cv, out store, out index) || Silent.Contains(cv)) { return false; }

        byte value = store[index];

        if (kind == 1) { return value == data; }

        if (kind == 2)
        {
            if ((data & 0xF0) != 0xE0) { Report("a bit write is not simulated"); }
            return ((value >> (data & 7)) & 1) == ((data >> 3) & 1);
        }

        if (kind != 3) { Report("a CV command that is not simulated: " + Hex(packet)); }

        Writes.Add((cv > 256 ? Cv[31] + "/" + Cv[32] + ":" : "") + cv + "=" + data);

        if (ReadOnly.Contains(cv)) { return false; }

        // CV 7 and 8 keep their value; writing 8 to CV 8 resets the decoder.
        if (store == Cv && (index == 7 || index == 8))
        {
            if (index == 8 && data == 8) { Cv = new Dictionary<int, byte>(factory); }
            return true;
        }

        store[index] = data;

        if (store == Cv && index == 1 && Cv1ClearsLong) { Cv[29] = (byte)(Cv[29] & ~0x20); }

        return true;
    }

    // Where a CV lives: CV 1 to 256, or a page of CV 257 to 512 chosen by CV 31 and 32. Page 0/0 is CV 1 to 256 again.
    bool Find(int cv, out Dictionary<int, byte> store, out int index)
    {
        store = Cv;
        index = cv;

        if (cv <= 256) { return Cv.ContainsKey(cv); }
        if (cv > 512) { return false; }

        if (Cv[31] == 0 && Cv[32] == 0) { index = cv - 256; return Cv.ContainsKey(index); }

        return Pages.TryGetValue(Cv[31] + "/" + Cv[32], out store) && store.ContainsKey(cv);
    }
}

// One opening of the port: the replies wait here until read, and are gone with the close.
public class LokSimPort
{
    public int ReadTimeout = 3000;
    public bool Closed;
    LokSimDevice device;
    Queue<byte> input = new Queue<byte>();

    public LokSimPort(LokSimDevice owner) { device = owner; }

    public void Write(byte[] buffer, int offset, int count)
    {
        if (Closed) { device.Report("written to a closed port"); }

        device.Frames++;

        if (device.UnplugAfter >= 0 && device.Frames > device.UnplugAfter)
        {
            throw new System.IO.IOException("The device is unplugged (frame " + device.Frames + ").");
        }

        // Send-LokFrame writes one frame per call: 7F 7F 01, sequence, payload, 81.
        if (count < 6 || buffer[offset] != 0x7F || buffer[offset + 1] != 0x7F || buffer[offset + 2] != 0x01 || buffer[offset + count - 1] != 0x81)
        {
            device.Report("not a frame from the host");
        }

        List<byte> payload = new List<byte>();

        for (int i = offset + 4; i < offset + count - 1; i++)
        {
            if (buffer[i] == 0x80) { i++; }
            else if (buffer[i] == 0x7F || buffer[i] == 0x81) { device.Report("an unescaped 7F or 81"); }

            payload.Add(buffer[i]);
        }

        Answer(buffer[offset + 3], device.Execute(payload.ToArray()));
        device.AfterExecute();
    }

    void Answer(byte sequence, byte[] reply)
    {
        input.Enqueue(0x7F); input.Enqueue(0x7F); input.Enqueue(0x02); input.Enqueue(sequence);

        foreach (byte b in reply)
        {
            if (b >= 0x7F && b <= 0x81) { input.Enqueue(0x80); }
            input.Enqueue(b);
        }

        input.Enqueue(0x81);
    }

    public int ReadByte()
    {
        if (Closed) { device.Report("read from a closed port"); }
        if (input.Count == 0) { throw new TimeoutException("Nothing arrived."); }
        return input.Dequeue();
    }

    public void Close() { Closed = true; }
}
'@
}

$tools = Join-Path $PSScriptRoot ../tools

# The tools wait for the track; the simulator only counts the time.
function Start-Sleep {
    param($Seconds, $Milliseconds)

    [LokSimDevice]::Current.Advance([int] (1000 * $Seconds + $Milliseconds))
}

$failed = 0

function Write-Check {
    param([string] $Name, [string] $Problem)

    if ($Problem) {
        $script:failed++
        "FAILED  ${Name}: $Problem"
    } else {
        "ok      $Name"
    }
}

# Nothing, or what differs.
function Get-Difference {
    param($Actual, $Expected, [string] $What)

    if ("$Actual" -cne "$Expected") {
        "${What}: '$Actual', not '$Expected'"
    }
}

# The error a script block ends in, or nothing.
function Get-Failure {
    param([scriptblock] $Block)

    try {
        $null = & $Block
    } catch {
        return $_.Exception
    }
}

# One test on a fresh device. The test returns what is wrong, or nothing.
function Test-Case {
    param([string] $Name, [scriptblock] $Test)

    $device = [LokSimDevice]::new()
    [LokSimDevice]::Current = $device

    & (Get-Module LokProgrammer) { param($Device) $script:TestDevice = $Device } $device

    $problem = $null

    try {
        $problem = & $Test $device
    } catch {
        $problem = "error: $($_.Exception.Message) at $($_.InvocationInfo.PositionMessage -replace '\s+', ' ')"
    }

    if ($device.PortOpen) {
        $problem = @($problem) + 'the port was left open'
    }

    if ($device.Fault) {
        $problem = @("the simulator: $($device.Fault)") + @($problem)
    }

    Write-Check $Name (@($problem) -join '; ')
}

# The stand-in takes the place of the real port for the tools. Any port but TEST is an error. Run in the module's scope.
$override = @'
function script:Connect-LokPort {
    param([string] $Port)

    if ($Port -ne 'TEST') {
        $script:TestDevice.Fault = "a test opened the port $Port"
        throw "A test opens the port TEST only, not $Port."
    }

    [pscustomobject] @{ Serial = $script:TestDevice.Open(); Sequence = 0 }
}
'@

# Runs a tool in a PowerShell of its own, stops it while the device holds, as Ctrl+C would, and lets it finish.
# Returns what went wrong, its warnings included, or nothing.
function Invoke-Interrupted {
    param($Device, [string] $Tool, [hashtable] $Arguments)

    $run = {
        param($Module, $Override, $Device, $Tool, $Arguments)

        $ErrorActionPreference = 'Stop'
        Import-Module $Module
        & (Get-Module LokProgrammer) ([scriptblock]::Create($Override))
        & (Get-Module LokProgrammer) { param($Device) $script:TestDevice = $Device } $Device

        function Start-Sleep { param($Seconds, $Milliseconds) [LokSimDevice]::Current.Advance([int] (1000 * $Seconds + $Milliseconds)) }

        & $Tool @Arguments
    }

    $ps = [powershell]::Create()

    try {
        $null = $ps.AddScript($run.ToString())

        foreach ($argument in (Get-Module LokProgrammer).Path, $override, $Device, (Join-Path $tools $Tool), $Arguments) {
            $null = $ps.AddArgument($argument)
        }

        $null = $ps.BeginInvoke()

        if (-not $Device.Held.WaitOne(20000)) {
            "the tool ended before the hold: $($ps.Streams.Error)"
            return
        }

        $stop = $ps.BeginStop($null, $null)

        while ($ps.InvocationStateInfo.State -eq 'Running') {
            [System.Threading.Thread]::Sleep(10)
        }

        $null = $Device.Release.Set()

        if (-not $stop.AsyncWaitHandle.WaitOne(20000)) {
            'the tool did not stop'
        }

        foreach ($record in $ps.Streams.Error) { "error: $record" }
        foreach ($record in $ps.Streams.Warning) { "warning: $record" }
    } finally {
        $null = $Device.Release.Set()
        $ps.Dispose()
    }
}

try {
    & (Get-Module LokProgrammer) ([scriptblock]::Create($override))

    Test-Case 'a test can open the port TEST only' {
        param($Device)

        $failure = Get-Failure { & $tools/Get-DccCv.ps1 -Port NONE -Cv 1 }

        # The guard's own error is rewrapped on its way out (no serial port NONE), so look at what it recorded.
        if (-not $failure -or $Device.Fault -ne 'a test opened the port NONE') {
            "no refusal: $failure $($Device.Fault)"
        }

        $Device.Fault = $null
    }

    Test-Case 'Get-DccCv.ps1 reads the simulated decoder' {
        param($Device)

        $rows = & $tools/Get-DccCv.ps1 -Port TEST -Cv 1, 8, 29

        Get-Difference ($rows | ForEach-Object { '{0}={1} {2}' -f $_.CV, $_.Value, $_.Confirmed }) '1=3 True 8=151 True 29=14 True' 'rows'
        Get-Difference $Device.Mode 0 'track mode after'
        Get-Difference $Device.Opens 1 'opens'
    }

    Test-Case 'a CV that never answers reads as 255, unconfirmed' {
        param($Device)

        $null = $Device.Silent.Add(5)
        $row = & $tools/Get-DccCv.ps1 -Port TEST -Cv 5

        Get-Difference "$($row.Value) $($row.Confirmed)" '255 False' 'CV 5'
    }

    Test-Case 'an empty programming track reads as 255, unconfirmed' {
        param($Device)

        $Device.Present = $false
        $row = & $tools/Get-DccCv.ps1 -Port TEST -Cv 8

        Get-Difference "$($row.Value) $($row.Confirmed)" '255 False' 'CV 8'
    }

    Test-Case 'Set-DccCv.ps1 writes, and a read-only CV is not confirmed' {
        param($Device)

        $null = $Device.ReadOnly.Add(5)
        $rows = & $tools/Set-DccCv.ps1 -Port TEST -Cv 3, 5 -Value 127, 1

        Get-Difference ($rows | ForEach-Object { '{0} {1}' -f $_.CV, $_.Confirmed }) '3 True 5 False' 'rows'
        Get-Difference "$($Device.Cv[3]) $($Device.Cv[5])" "127 $(5 * 7 % 251)" 'memory'
        Get-Difference $Device.Writes '3=127 5=1' 'writes'
        Get-Difference $Device.Mode 0 'track mode after'
    }

    Test-Case 'CV 31 and 32 choose the page behind CV 257 to 512' {
        $null = & $tools/Set-DccCv.ps1 -Port TEST -Cv 31, 32 -Value 16, 1
        $row = & $tools/Get-DccCv.ps1 -Port TEST -Cv 300

        Get-Difference "$($row.Value) $($row.Confirmed)" "$((300 + 3) % 253) True" 'CV 300 of page 16/1'
    }

    Test-Case 'page 0/0 is CV 1 to 256 again' {
        $null = & $tools/Set-DccCv.ps1 -Port TEST -Cv 31, 32 -Value 0, 0
        $row = & $tools/Get-DccCv.ps1 -Port TEST -Cv 264

        Get-Difference "$($row.Value) $($row.Confirmed)" '151 True' 'CV 264 on page 0/0'
    }

    Test-Case 'CV 15 and 16 lock the decoder until they match' {
        param($Device)

        $Device.Cv[16] = 1
        $locked = & $tools/Get-DccCv.ps1 -Port TEST -Cv 1
        $null = & $tools/Set-DccCv.ps1 -Port TEST -Cv 15 -Value 1
        $open = & $tools/Get-DccCv.ps1 -Port TEST -Cv 1

        Get-Difference "$($locked.Confirmed) $($open.Confirmed) $($open.Value)" 'False True 3' 'CV 1, locked and not'
    }

    Test-Case 'writing CV 1 can clear the long-address bit' {
        param($Device)

        $Device.Cv1ClearsLong = $true
        $Device.Cv[29] = 38
        $null = & $tools/Set-DccCv.ps1 -Port TEST -Cv 1 -Value 5

        Get-Difference "$($Device.Cv[1]) $($Device.Cv[29])" '5 6' 'CV 1 and 29'
    }

    # With bit 04 set (a decoder on the track) and clear (nothing on the main track).
    foreach ($present in $true, $false) {
        $kind = if ($present) { 'with a decoder' } else { 'on an empty track' }

        Test-Case "a main-track packet names the track off and an overcurrent, $kind" {
            param($Device)

            $Device.Present = $present
            $stop = @{ Repeat = 4; Packet = 0x03, 0x3F, 0x80, 0xBC }
            $session = Invoke-LokProgrammer -Port TEST

            try {
                $failure = Get-Failure { Invoke-LokProgrammer -Session $session -MainPacket $stop }

                if (-not $failure -or $failure.Message -notlike 'The track is off.*' -or ($failure.Data['Status'] -band 0x0A)) {
                    "track off: $failure $($failure.Data['Status'])"
                }

                Invoke-LokProgrammer -Session $session -Track Main -Current 0
                $failure = Get-Failure { Invoke-LokProgrammer -Session $session -MainPacket $stop }

                if (-not $failure -or $failure.Message -notlike '*overcurrent*' -or -not ($failure.Data['Status'] -band 0x08)) {
                    "overcurrent: $failure $($failure.Data['Status'])"
                }

                Invoke-LokProgrammer -Session $session -Track Off
                $Device.Advance(1000)
                Invoke-LokProgrammer -Session $session -Track Main -Current 500
                Invoke-LokProgrammer -Session $session -MainPacket $stop
                Get-Difference $Device.Repeating '03 3F 80 BC' 'repeating'
            } finally {
                Invoke-LokProgrammer -Session $session -Close
            }
        }
    }

    Test-Case 'the simulator rejects a second open and a track back on too soon' {
        param($Device)

        $session = Invoke-LokProgrammer -Port TEST

        try {
            $failure = Get-Failure { Invoke-LokProgrammer -Port TEST }
            Get-Difference "$([bool] $failure) $($Device.Fault)" 'True the port was opened while it was open' 'second open'
            $Device.Fault = $null

            Invoke-LokProgrammer -Session $session -Track Off
            $failure = Get-Failure { Invoke-LokProgrammer -Session $session -Track Main -Current 500 }
            Get-Difference "$([bool] $failure) $($Device.Fault)" 'True the track went on less than 1 s after off' 'on too soon'
            $Device.Fault = $null
        } finally {
            Invoke-LokProgrammer -Session $session -Close
        }
    }

    Test-Case 'the simulator rejects a service-mode packet on the main track' {
        param($Device)

        $session = Invoke-LokProgrammer -Port TEST

        try {
            Invoke-LokProgrammer -Session $session -Track Main -Current 500
            $failure = Get-Failure { Invoke-LokProgrammer -Session $session -Reset 3 }

            if (-not $failure -or $Device.Fault -ne 'a service-mode packet on the main track') {
                "no fault: $failure $($Device.Fault)"
            }

            $Device.Fault = $null
        } finally {
            Invoke-LokProgrammer -Session $session -Close
        }
    }

    Test-Case 'the commands drive and switch, and the track stays on until Set-DccTrack.ps1 Off' {
        param($Device)

        & $tools/Set-DccTrack.ps1 Main -Port TEST
        Get-Difference "$($Device.Mode) $($Device.Limit) $($Device.Repeating)" '1 500 FF 00 FF' 'after Main'
        & $tools/Set-DccLoco.ps1 -Port TEST -Address 3 -Speed 10 -Function 0
        Get-Difference "$($Device.Mode) $($Device.Repeating)" '1 03 3F 8B B7' 'after the locomotive'
        & $tools/Set-DccSwitch.ps1 -Port TEST -Address 5 -Position Diverging
        Get-Difference "$($Device.Mode) $($Device.Repeating)" '1 82 F0 72' 'after the switch'
        & $tools/Set-DccTrack.ps1 Off -Port TEST
        Get-Difference $Device.Mode 0 'after Off'
    }

    Test-Case 'with the track off, Set-DccLoco.ps1 and Set-DccSwitch.ps1 fail, leave it off and warn of nothing' {
        param($Device)

        try { & $tools/Set-DccLoco.ps1 -Port TEST -Address 3 -Speed 20 -WarningVariable fromLoco } catch { $loco = $_.Exception.Message }
        try { & $tools/Set-DccSwitch.ps1 -Port TEST -Address 1 -Position Straight -WarningVariable fromSwitch } catch { $switched = $_.Exception.Message }

        Get-Difference "$($loco -like 'The track is off.*') $($switched -like 'The track is off.*')" 'True True' 'errors'
        Get-Difference "$($Device.Mode) $($Device.Sent.Count)$fromLoco$fromSwitch" '0 0' 'track, packets and warnings'
    }

    foreach ($present in $true, $false) {
        $loaded = if ($present) { 'with a decoder' } else { 'on an empty track' }

        Test-Case "Set-DccTrack.ps1 Main switches off again after an overcurrent, $loaded" {
            param($Device)

            $Device.Present = $present
            try { & $tools/Set-DccTrack.ps1 Main -Port TEST -Current 0 } catch { $message = $_.Exception.Message }

            Get-Difference ($message -like '*overcurrent*') $true "the error '$message'"
            Get-Difference $Device.Mode 0 'track after'
        }

        Test-Case "an overcurrent during Set-DccSwitch.ps1 ends without a warning, $loaded" {
            param($Device)

            $Device.Present = $present
            & $tools/Set-DccTrack.ps1 Main -Port TEST
            $Device.IdleLoad = 600
            try { & $tools/Set-DccSwitch.ps1 -Port TEST -Address 1 -Position Straight -WarningVariable fromSwitch } catch { $message = $_.Exception.Message }

            Get-Difference ($message -like '*overcurrent*') $true "the error '$message'"
            Get-Difference "$($Device.Tripped)$fromSwitch" 'True' 'tripped, and warnings'
        }
    }

    Test-Case 'Set-DccSwitch.ps1 sends "deactivate" at once when it is interrupted' {
        param($Device)

        & $tools/Set-DccTrack.ps1 Main -Port TEST

        # The next main-track frame is "activate".
        $Device.HoldAt = $Device.Sent.Count + 1
        Invoke-Interrupted $Device 'Set-DccSwitch.ps1' @{ Port = 'TEST'; Address = 1; Position = 'Straight' }

        # Once at once, and once more because the reply it read was the interrupted call's.
        Get-Difference ($Device.Sent -join ', ') '20 FF 00 FF, 28 81 F9 78, 4 81 F1 70, 4 81 F1 70' 'packets'
        Get-Difference $Device.Repeating '81 F1 70' 'left on the track'
    }

    Test-Case 'Set-DccTrack.ps1 Main switches off again when it is interrupted' {
        param($Device)

        $Device.HoldAt = 1
        Invoke-Interrupted $Device 'Set-DccTrack.ps1' @{ Port = 'TEST'; Track = 'Main' }

        Get-Difference "$($Device.Mode) $($Device.Sent -join ', ')" '0 20 FF 00 FF' 'track and packets'
    }

    Test-Case 'Set-DccSwitch.ps1 warns when "deactivate" cannot go out, and keeps the first error' {
        param($Device)

        & $tools/Set-DccTrack.ps1 Main -Port TEST

        # The query and "activate" get through, nothing after them.
        $Device.UnplugAfter = $Device.Frames + 2
        try { & $tools/Set-DccSwitch.ps1 -Port TEST -Address 1 -Position Straight -WarningVariable fromSwitch -WarningAction SilentlyContinue } catch { $message = $_.Exception.Message }

        Get-Difference ($message -like "*(frame $($Device.UnplugAfter + 1))*") $true "the first error '$message'"
        Get-Difference ("$fromSwitch" -like '*may still be powered*') $true "warnings '$fromSwitch'"
    }

    Test-Case 'Set-DccTrack.ps1 warns when it cannot switch off again' {
        param($Device)

        # The query, off and on get through, not the idle packets.
        $Device.UnplugAfter = 3
        try { & $tools/Set-DccTrack.ps1 Main -Port TEST -WarningVariable fromTrack -WarningAction SilentlyContinue } catch { $message = $_.Exception.Message }

        Get-Difference ($message -like '*(frame 4)*') $true "the first error '$message'"
        Get-Difference ("$fromTrack" -like '*may still be on*') $true "warnings '$fromTrack'"
    }
} finally {
    Remove-Module LokProgrammer

    if ($imported) {
        Import-Module $imported.Path -Global
    }
}

exit [int] ($failed -gt 0)
