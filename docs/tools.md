# Using the tools

The commands below run from the project folder, in _PowerShell_. Installing and finding the port come first: [Installation](../README.md#installation). Every command that talks to the device takes `-Port`, `COM7` if left out, and `Get-Help .\tools\Set-DccLoco.ps1 -Full`, with any command's name, shows what it takes.

**What has been tried.** Reading and writing CVs have run with real decoders, but not with the latest changes to the code under them. Everything else has run against a [simulated decoder](../exchanges/README.md), and on the device at most with an empty track: treat its first use on a real decoder as a test.

## Reading CVs

```powershell
.\tools\Get-DccCv.ps1 -Cv 29
.\tools\Get-DccCv.ps1 -Cv 1, 2, 3, 4, 5
.\tools\Get-DccCv.ps1 -Port COM5 -Cv 262
```

| Parameter | Meaning |
| --- | --- |
| `-Cv` | One or more CV numbers, 1 to 1024. Without it, CV 7 and CV 8 (the decoder's version and maker) |
| `-Port` | The COM port. `COM7` if left out |

It returns one row per CV:

| Column | Meaning |
| --- | --- |
| `CV` | The CV number |
| `Value` | The value read, 0 to 255 |
| `Confirmed` | `True` if the decoder, asked "is the value this?", said yes |

Trust a row only when `Confirmed` is `True`. The value is read bit by bit and then checked as a whole; a `False` means the read and the check disagree, and the value is probably wrong.

A read takes about 2 seconds, plus about 1 second for each CV. The track is switched off when it ends, however it ends.

## Writing CVs

```powershell
.\tools\Set-DccCv.ps1 -Cv 29 -Value 6
.\tools\Set-DccCv.ps1 -Cv 3, 4 -Value 10, 12
```

| Parameter | Meaning |
| --- | --- |
| `-Cv` | One or more CV numbers, 1 to 1024 |
| `-Value` | The value for each CV, 0 to 255. As many values as CVs: the first CV gets the first value |
| `-Port` | The COM port. `COM7` if left out |
| `-WhatIf` | Says what it would write, and does nothing |
| `-Confirm` | Asks before each CV; all questions come before the track goes on |

It returns one row per CV written:

| Column | Meaning |
| --- | --- |
| `CV` | The CV number |
| `Value` | The value written |
| `Acknowledged` | `True` if the decoder acknowledged the write |
| `Confirmed` | `True` if reading the CV back gave the value written |

`Confirmed` is the check. `Acknowledged` can be `False` for a write that worked: the decoder acknowledges once it has stored the value, which can be after the moment the device listens.

**Write down the old value first**, with `Get-DccCv.ps1`, or keep a [backup](#backing-up-comparing-and-restoring) of the decoder. A CV can hold several settings in its bits, and a wrong value is not undone by itself. A safe first try is CV 29 on a decoder you have read: bit 5 (value 32) chooses between the short address in CV 1 and the long one in CV 17 and CV 18. Read CV 29, write it with that bit flipped (38 becomes 6), try the locomotive on its address, then write the old value back.

**CV 7 and CV 8** hold the decoder's version and maker, and cannot be changed. A write to them is a command, and a write to CV 8 resets the decoder (the NMRA standard S-9.2.3 gives 8 as the value for a factory reset). They are not verified, so `Confirmed` is empty for them.

## Identifying a decoder

```powershell
.\tools\Get-DccDecoder.ps1
```

`Get-DccDecoder.ps1` reads CV 1, 7, 8, 17, 18, 19, 20 and 29, and CV 107 and 108 if CV 8 says that the maker's number is there, writes nothing and returns one object:

| Field | Meaning |
| --- | --- |
| `ManufacturerId` | The maker's NMRA number: CV 8, or CV 107 and 108 if CV 8 is 238 |
| `Manufacturer` | The maker's name, for ESU (151) and train-o-matic (78) only |
| `Version` | CV 7, the decoder's version |
| `Address` | The address in use: CV 1 (short), or CV 17 and 18 (long), whichever CV 29 bit 5 chooses |
| `LongAddress` | `True` for a long address |
| `ConsistAddress` | From CV 19 and 20; empty without a consist |
| `Accessory` | `True` for an accessory decoder (CV 29 bit 7), which has no locomotive address |

A field whose CVs are not confirmed stays empty, and so does the address if the CVs hold no valid one. If no CV is confirmed, a warning asks whether a decoder is on the track.

## Changing the address

```powershell
.\tools\Set-DccAddress.ps1 -Address 1013
.\tools\Set-DccAddress.ps1 -Address 3 -WhatIf
```

Addresses 1 to 127 go into CV 1 as the short address, 128 to 10239 into CV 17 and 18 as the long one. CV 29 bit 5 is set to match, its other bits stay, and it is written last, only once the address is confirmed. Every CV written is read back, one row each: `CV`, `Value` and `Confirmed`. `-WhatIf` and `-Confirm` ask once, for the address as a whole, before the port opens.

An accessory decoder is left alone. A consist address (CV 19 and 20) stays as it is, and a warning says so: while it is set, the locomotive takes driving commands there, not at its own address.

## Backing up, comparing and restoring

```powershell
.\tools\Backup-DccCv.ps1 -Path decoder.csv
.\tools\Backup-DccCv.ps1 -Path sounds.csv -Page 16/0, 16/1
.\tools\Compare-DccCv.ps1 -Reference decoder.csv -Difference later.csv
.\tools\Restore-DccCv.ps1 -Path decoder.csv -WhatIf
.\tools\Restore-DccCv.ps1 -Path decoder.csv
```

A backup is a CSV file with the columns `CV31`, `CV32`, `CV`, `Value` and `Confirmed`; outside pages, `CV31` and `CV32` are empty.

| Command | Does | Writes to the decoder |
| --- | --- | --- |
| `Backup-DccCv.ps1` | Reads CV 1 to 256, or those of `-Cv`, into the file. `-Page 16/0` adds CV 257 to 512 of that page | Nothing without `-Page`; with it, CV 31 and CV 32, put back at the end |
| `Compare-DccCv.ps1` | Lists the CVs that differ, are in only one file, or are unconfirmed in either | Nothing; it needs no device |
| `Restore-DccCv.ps1` | Writes the CVs that differ from the decoder's, in ascending order, each checked | Those CVs |

A backup of all 256 CVs takes about 3 minutes, and each page as long again. An existing file is not overwritten without `-Force`. Pages `0/0` and `0/2` are refused: they reach other CVs under other numbers ([RCN-225](https://normen.railcommunity.de/RCN-225.pdf)).

A restore never writes CV 7 and CV 8, nor the decoder's lock, CV 15 and CV 16, whose differences it only reports, and it skips the rows the file could not confirm. CV 31 and CV 32 only choose the pages and are set last, to the file's values or as they were. If they don't read back as a page's, the restore stops before writing that page. Writing CV 1 can clear CV 29's bit 5, so CV 29 is read again at the end and put back. The address is restored like any other CV.

A restore stops before writing anything if CV 7 or CV 8 cannot be read, or differ from the file's, since the decoder may be another one; `-Force` restores despite a difference. `-WhatIf` lists what would be written; it still reads the decoder, and leaves out the pages, since reading one writes CV 31 and CV 32. `-Confirm` asks before each CV.

## Driving and switching

**To stop everything:** `.\tools\Set-DccTrack.ps1 Off`. The device repeats the last packet until it is told otherwise, so a locomotive keeps running after the command that started it ends, and also if _PowerShell_ or the PC crashes. While a command runs, it holds the port, so stop a [showcase](#showcases) with Ctrl+C in its window; that switches the track off too. Opening the port can take more than 5 s if the device leaves the first query unanswered, so keep the plug within reach.

The device has a single track output, and it is the main track while the main track is on, so several locomotives and switch decoders can sit on it. Reading and writing CVs is different: a CV write carries no address and reaches every decoder on the output. Before the next CV command, leave only the decoder it is meant for connected.

```powershell
.\tools\Set-DccTrack.ps1 Main
.\tools\Set-DccLoco.ps1 -Address 3 -Speed 30 -Function 0
.\tools\Set-DccLoco.ps1 -Address 3 -Speed 0
.\tools\Set-DccSwitch.ps1 -Address 1 -Position Diverging
.\tools\Set-DccTrack.ps1 Off
```

### The track

`Set-DccTrack.ps1 Main` switches the track off, waits 1 s, switches it on and sends idle packets, since the rails carry nothing before the first packet. `-Current` sets the limit, 500 mA unless given, up to 1120 mA in steps of 10; above it, the device switches the track off. `Main` on a running track interrupts it for that second.

### Locomotives

`Set-DccLoco.ps1 -Address 3 -Speed 30` sends the speed (0 to 126, 0 stops) and the direction, `Forward` unless `-Direction Reverse` is given. Addresses 1 to 127 go out as short ones, 128 to 10239 as long ones. `-Function 0, 4` switches F0 and F4 on and all others off, `-Function @()` all off; without `-Function`, the functions stay as they are. A stopped decoder reads the direction too, as for the headlights.

Only the last packet repeats. A command to another locomotive or to a switch ends the repeat for this one: it keeps its last speed, unless its decoder has a packet time-out set (CV 11). A locomotive in a consist takes speed and direction at its consist address.

If lights and sounds answer but the locomotive does not move, please report it: ESU's software sends a command after switching the main track on, `16 01`, that these tools leave out ([unknowns](unknowns.md#12-16)).

### Switches

`Set-DccSwitch.ps1 -Address 1 -Position Diverging` gives the switch decoder "activate" for about 200 ms, then "deactivate". If the command fails or is interrupted, "deactivate" goes out again; if that fails too, a warning says that the switch may still be powered, and `Set-DccTrack.ps1 Off` ends that.

Addresses count linearly, as in [RCN-213](https://normen.railcommunity.de/RCN-213.pdf): address 1 is DCC accessory address 4. A switch decoder set up with a command station that counts from DCC address 0 answers here 4 lower: its 5 is 1 here, and its 1 to 4 are 2045 to 2048. Section 2.1 of the standard also describes an older numbering that departs from this one in blocks of 4 above address 252.

## Showcases

The showcases are built from `Set-DccTrack.ps1` and `Set-DccLoco.ps1`, to show what these compose into. Watch the locomotive, on rollers or a track with room both ways, with the plug within reach: a command says what it sends, not what happens.

```powershell
.\tools\Test-DccLoco.ps1 -Address 3
.\tools\Measure-DccCurrent.ps1 -Address 3
```

`Test-DccLoco.ps1` switches the track on, switches each function of `-Function` (F0 unless given) on and off, drives forward, stops, drives reverse, stops and switches the track off. Each step lasts 3 s (`-Seconds`) and is printed as it starts. `-Speed` sets the speed step, 40 unless given, and `-Current` the limit.

`Measure-DccCurrent.ps1` searches for the lowest current limit on which the locomotive starts and runs, in steps of 10 mA. For each limit, it switches the track off for 2 s and on again, drives for 2 s and watches for an overcurrent; the direction changes with each try. It tries `-Maximum` (1000 mA unless given) first, takes about 8 tries of 7 s and returns the address, the speed step and the current in mA.

It is a showcase, not a measuring instrument:

- It finds what the start needs, not the current while running.
- It rests on the device's own cut-off, whose timing is not known.
- Each try is a cold start, so charging the decoder's capacitors may trip it as well as the motor can.
- The device cannot see whether the locomotive moves. One that does not respond, for a wrong address or a consist, passes on what its decoder draws at rest.

It compares locomotives; it does not measure them exactly.

## Troubleshooting

| What you see | What it means | What to do |
| --- | --- | --- |
| "running scripts is disabled on this system", or "is not digitally signed" | Windows blocks the scripts | [Installation](../README.md#installation), step 3 |
| "There is no serial port COM7. Ports present: …" | The port does not exist | Use one of the ports in the message with `-Port`; if none is the adapter, check the cable and [installation](../README.md#installation), step 4 |
| "COM7 is in use by another program…" | ESU's software, or an earlier run, holds the port | Close ESU's software; if a run was cut off, close PowerShell and open it again |
| "Nothing on COM7 answered 02 00 in 10 tries…" | The port is not the LokProgrammer's, or the device is off | Check its power and the port number |
| `Confirmed` is `False`, or values like 255 and 0 that do not fit the decoder | The decoder does not answer reliably | Clean the wheels and the track contacts, try again; some decoders (a Fleischmann one did) cannot be read this way at all |
| `Acknowledged` is `False` after a write, `Confirmed` is `True` | Normal | Nothing |
| "The LokProgrammer switched the track off: overcurrent." | The track drew more than the current limit: a short, such as a derailed wheel, or a load above the limit | Remove the short. Then run a CV command again, or, for driving, `Set-DccTrack.ps1 Main`, with a higher `-Current` if the load needs it, as a switch drive's pulse may |
| "The track is off." | A driving or switching command found the track off; it never switches it on | `.\tools\Set-DccTrack.ps1 Main` |
| An error with "answered" and a row of bytes, such as "34 answered 7F-7F-02-…" | The device refused a command, or its reply was not the one expected; the sixth byte says why ([replies](protocol.md#62-replies)) | Run it again. If it comes back, unplug the device's power and plug it in again |
| The same, ending in "with no acknowledgement byte" | The reply was too short to say whether the decoder acknowledged | The same. No device has been seen doing this, so a report is welcome |
| "The track may still be on" | The run ended and the track could not be switched off | `.\tools\Set-DccTrack.ps1 Off`; if that fails too, unplug the device's power |
