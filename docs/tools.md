# Using the tools

The commands below run from the project folder, in _PowerShell_. Installing and finding the port come first: [Installation](../README.md#installation). Every command that talks to the device takes `-Port`, `COM7` if left out, and `Get-Help .\tools\Set-DccDecoder.ps1 -Full`, with any command's name, shows what it takes.

**What has been tried.** On 2026-12-27, every command ran on a real _LokProgrammer_ with real decoders: CVs read and written, a paged one among them, an address changed, a locomotive driven, its start current searched for and a turnout switched. On 2026-12-28, they were merged into the 4 commands below, and all of it but the paged CVs and the address change ran again. CV 1 to 256 of an ESU decoder were saved, 2 of them changed and the whole file written back; a second save matched the first.

## Reading CVs

```powershell
.\tools\Get-DccDecoder.ps1 -Cv 29
.\tools\Get-DccDecoder.ps1 -Cv 1, 2, 3, 4, 5
.\tools\Get-DccDecoder.ps1 -Port COM5 -Cv 262
```

| Parameter | Meaning |
| --- | --- |
| `-Cv` | One or more CV numbers, 1 to 1024. Without it, the command [identifies the decoder](#identifying-a-decoder) |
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
.\tools\Set-DccDecoder.ps1 -Cv 29 -Value 6
.\tools\Set-DccDecoder.ps1 -Cv 3, 4 -Value 10, 12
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

**Write down the old value first**, with `Get-DccDecoder.ps1`, or [save all of them](#saving-comparing-and-restoring-cvs). A CV can hold several settings in its bits, and a wrong value is not undone by itself. A safe first try is CV 29 on a decoder you have read: bit 5 (value 32) chooses between the short address in CV 1 and the long one in CV 17 and CV 18. Read CV 29, write it with that bit flipped (38 becomes 6), try the locomotive on its address, then write the old value back.

**CV 7 and CV 8** hold the decoder's version and maker, and cannot be changed. A write to them is a command, and a write to CV 8 resets the decoder (the NMRA standard S-9.2.3 gives 8 as the value for a factory reset). They are not verified, so `Confirmed` is empty for them.

## Identifying a decoder

```powershell
.\tools\Get-DccDecoder.ps1
```

Without `-Cv`, `Get-DccDecoder.ps1` reads CV 1, 7, 8, 17, 18, 19, 20 and 29, and CV 107 and 108 if CV 8 says that the maker's number is there, writes nothing and returns one object:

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

Some accessory decoders leave bit 7 of CV 29 at 0, and then their CVs are read as a locomotive's. A _DECODERWERK_ 80101 switch drive showed `Accessory` as `False` and a `ConsistAddress` of 3, though it has none. Its address is in CV 20 and 21, as its manual says; for such a decoder, look there and read the CVs with `-Cv`.

## Changing the address

A multi-function decoder keeps a short address, 1 to 127, in CV 1, and a long one, 128 to 10239, in CV 17 and 18. Bit 5 of CV 29 (value 32) chooses the long one, and the other bits of CV 29 have to stay as they are:

```powershell
# Read CV 29 first; go on only if Confirmed is True
$row = .\tools\Get-DccDecoder.ps1 -Cv 29
$row

# A long address
$address = 1013
.\tools\Set-DccDecoder.ps1 -Cv 17, 18, 29 -Value (192 + ($address -shr 8)), ($address -band 255), ($row.Value -bor 32)

# Or a short one
.\tools\Set-DccDecoder.ps1 -Cv 1, 29 -Value 3, ($row.Value -band 223)
```

CV 29 goes last, since writing CV 1 can clear its bit 5. `Get-DccDecoder.ps1` then shows the address in use. If it shows a `ConsistAddress` too, the locomotive takes driving commands there, until CV 19 and CV 20 are 0.

## Saving, comparing and restoring CVs

With `-Cv`, `Get-DccDecoder.ps1` returns rows, so _PowerShell_'s own commands save and compare them, and `Set-DccDecoder.ps1` writes them back:

```powershell
# Save CV 1 to 256; the range needs its parentheses
.\tools\Get-DccDecoder.ps1 -Cv (1..256) | Export-Csv decoder.csv -NoTypeInformation

# Write them back
$rows = Import-Csv decoder.csv | Where-Object { $_.Confirmed -eq 'True' -and $_.CV -notin 7, 8, 15, 16 }
.\tools\Set-DccDecoder.ps1 -Cv $rows.CV -Value $rows.Value

# Compare two saved files
Compare-Object (Import-Csv decoder.csv) (Import-Csv later.csv) -Property CV, Value
```

Keep the filter when writing back. An unconfirmed row is probably wrong (`Confirmed` is text after `Import-Csv`, hence `'True'`), CV 7 and CV 8 are [commands, not values](#writing-cvs), and CV 15 and CV 16 are the decoder's lock. The rows go out in ascending order, so CV 29 is written after CV 1, which can clear its bit 5. Nothing checks that the file came from this decoder, and every row that passes the filter is written, not only the differences.

CV 257 to 512 change meaning with the page that CV 31 and CV 32 select, so they are not part of this: set both, check that they read back, then read or write the page ([procedure](procedures.md#8-paged-cvs)).

## Driving and switching

**To stop everything:** `.\tools\Set-DccTrack.ps1 Off`. The device repeats the last packet until it is told otherwise, so a locomotive keeps running after the command that started it ends, and also if _PowerShell_ or the PC crashes. While a command runs, it holds the port, so stop [the showcase](#the-showcase) with Ctrl+C in its window; that switches the track off too. Opening the port can take more than 5 s if the device leaves the first query unanswered, so keep the plug within reach.

The device has a single track output, and it is the main track while the main track is on, so several locomotives and switch decoders can sit on it. Reading and writing CVs is different: a CV write carries no address and reaches every decoder on the output. Before the next CV command, leave only the decoder it is meant for connected.

```powershell
.\tools\Set-DccTrack.ps1 Main
.\tools\Set-DccDecoder.ps1 -MultiFunction 3 -Speed 30 -Function 0
.\tools\Set-DccDecoder.ps1 -MultiFunction 3 -Speed 0
.\tools\Set-DccDecoder.ps1 -Accessory 1 -Position Diverging
.\tools\Set-DccTrack.ps1 Off
```

DCC knows two kinds of decoder: **multi-function decoders**, in locomotives and other vehicles, and **accessory decoders**, for switches and the like. Each kind has its own addresses and packets (the NMRA standard S-9.2.1, section 2.1), so `-MultiFunction 1` and `-Accessory 1` are different decoders. `-WhatIf` says what would be sent, and sends nothing.

### The track

`Set-DccTrack.ps1 Main` switches the track off, waits 1 s, switches it on and sends idle packets, since the rails carry nothing before the first packet. `-Current` sets the limit, 500 mA unless given, up to 1120 mA in steps of 10; above it, the device switches the track off. `Main` on a running track interrupts it for that second.

### Multi-function decoders

`Set-DccDecoder.ps1 -MultiFunction 3 -Speed 30` sends the speed (0 to 126, 0 stops) and the direction, `Forward` unless `-Direction Reverse` is given. Addresses 1 to 127 go out as short ones, 128 to 10239 as long ones. `-Function 0, 4` switches F0 and F4 on and all others off, `-Function @()` all off; without `-Function`, the functions stay as they are, and without `-Speed`, the speed does. A stopped decoder reads the direction too, as for the headlights.

Only the last packet repeats. A command to another locomotive or to a switch ends the repeat for this one: it keeps its last speed, unless its decoder has a packet time-out set (CV 11). A locomotive in a consist takes speed and direction at its consist address.

### Accessory decoders

`Set-DccDecoder.ps1 -Accessory 1 -Position Diverging` gives the switch decoder "activate" for about 200 ms, then "deactivate". If the command fails or is interrupted, "deactivate" goes out again; if that fails too, a warning says that the switch may still be powered, and `Set-DccTrack.ps1 Off` ends that.

Addresses count linearly, as in [RCN-213](https://normen.railcommunity.de/RCN-213.pdf): address 1 is DCC accessory address 4. A switch decoder set up with a command station that counts from DCC address 0 answers here 4 lower: its 5 is 1 here, and its 1 to 4 are 2045 to 2048. Section 2.1 of the standard also describes an older numbering that departs from this one in blocks of 4 above address 252.

## The showcase

`Test-DccDecoder.ps1` is built from `Set-DccTrack.ps1` and `Set-DccDecoder.ps1`, to show what these compose into. Watch the locomotive, on rollers or a track with room both ways, with the plug within reach: a command says what it sends, not what happens.

```powershell
.\tools\Test-DccDecoder.ps1 -MultiFunction 3
.\tools\Test-DccDecoder.ps1 -MultiFunction 3 -MeasureCurrent
```

It switches the track on, switches each function of `-Function` (F0 unless given) on and off, drives forward, stops, drives reverse, stops and switches the track off. Each step lasts 3 s (`-Seconds`) and is printed as it starts. `-Speed` sets the speed step, 40 unless given, and `-Current` the limit.

With `-MeasureCurrent`, it then searches for the lowest current limit on which the locomotive starts and runs, in steps of 10 mA. For each limit, it switches the track off for 2 s and on again, drives for 3 s and watches for an overcurrent; the direction changes with each try. It starts below `-Current` (500 mA unless given), which the test has just run on, takes about 6 tries of 8 s and returns the address, the speed step and the current in mA.

The search is a showcase, not a measuring instrument:

- It finds the highest draw of a try's 3 s, the start included, so the speed step matters.
- Each limit is tried in one direction, and the direction alternates. If forward and reverse differ, the result mixes them; a second run with `-Current 1000` tries the limits below 500 mA the other way round.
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
| An error with "answered" and a row of bytes, such as "34 answered 7F-7F-02-…" | The device refused a command; the sixth byte says why ([replies](protocol.md#62-replies)) | Run it again. If it comes back, unplug the device's power and plug it in again |
| The same, ending in "with no acknowledgement byte" | The reply was too short to say whether the decoder acknowledged | The same. No device has been seen doing this, so a report is welcome |
| "The track may still be on" | The run ended and the track could not be switched off | `.\tools\Set-DccTrack.ps1 Off`; if that fails too, unplug the device's power |
| "Failed to close the serial connection" | The port did not close, as can happen if the cable comes out. Without another error, the command itself worked | Plug the cable in again. If the port stays busy, open a new _PowerShell_ window |
