<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

# bc250-sbl: how it was made

This page records how `bc250-sbl.efi` was designed, built and tested, in the order it happened. It is the source
for a later wiki chapter. Board: ASRock AMD BC-250, stock BIOS P5.00 (05/03/2022), Bazzite 45, kernel 7.3.5.

## 1. Where the idea came from

The question was whether PSWloader, a project that boots Windows 11 on a PlayStation 5, can be ported to the
BC-250. The two machines share a chip family, so it looked plausible. It is not worth doing:

| PSWloader part | Why it does not carry over |
|---|---|
| GameOS payload and custom UEFI firmware | The BC-250 has a normal AMI BIOS and boots an OS by itself |
| Ethernet, Wi-Fi, Bluetooth, M.2 drivers | They drive Sony's own chips. The BC-250 has Realtek Ethernet and a standard M.2 slot |
| Power and LED driver | It talks to Sony's console controller, which the BC-250 does not have |
| GPU driver | It is a port of `amdgpu-wddm`, a driver that was written for the BC-250 in the first place |
| Secure Boot and software TPM | They live inside PSWloader's own firmware. The BC-250 BIOS has neither |

What the BC-250 lacks on Windows is something else: the BIOS's CPU power tables are broken, so the CPU never
changes frequency and never idles. Linux has a fix that loads replacement tables from the boot loader. Windows has
no such mechanism. A small program that runs before the operating system can fix the tables for both.

## 2. What is wrong in the BIOS

Measured on the board with a read-only survey script. The ACPI tables it copied are the input of the tests. They
are not in the repository (see the README):

- The DSDT declares the processors as `\_PR.P000` to `\_PR.P00F`, with processor IDs 1 to 16.
- The BIOS's idle-state table (SSDT, OEM table ID `AMD CPU`) attaches to `\_PR.C000` to `\_PR.C00B`. These names
  do not exist. The kernel logs 12 errors, `Could not resolve symbol [\_PR.C000], AE_NOT_FOUND`, and drops the
  table. Result: no idle states.
- No table publishes P-states. Result: no frequency scaling. `cpupower frequency-info` reports "no or unknown
  cpufreq driver".
- The DSDT calls three methods, `\APTS`, `\AWAK` and `\AFN7`, that no table defines.
- The firmware has no Secure Boot variables and no TPM.

The hardware is fine. The CPU defines 8 P-states in its registers, and the idle I/O port is configured:

| P-state | Register `C001006x` | Frequency |
|---|---|---|
| P0 | `8000000048140880` | 3200 MHz |
| P1 | `8000000046540866` | 2550 MHz |
| P2 | `8000000045D4085D` | 2325 MHz |
| P3 | `8000000044D40A62` | 1960 MHz |
| P4 | `8000000044940A5B` | 1820 MHz |
| P5 | `8000000044140C60` | 1600 MHz |
| P6 | `8000000043140E59` | 1271 MHz |
| P7 | `8000000042141860` |  800 MHz |

Frequency is `CpuFid * 200 / CpuDfsId` MHz (bits 7:0 and 13:8). `C0010073` holds `0x413`, so reading I/O port
`0x414` enters C2.

The stock board enables 12 processors with APIC IDs 0 to 5 and 8 to 13. The gap is the two cores that the 8-core
unlock turns on.

## 3. What the program does

`bc250-sbl.efi` is a UEFI application. The firmware starts it in place of the operating system's boot loader.

1. It checks the CPU: vendor AMD, family 17h, model 47h. On any other machine it changes nothing.
2. It reads the P-state registers, the idle I/O address and the BIOS's MADT.
3. It builds two tables in memory:
    - `BC250PM`: `_PCT`, `_PSS`, `_PPC`, `_PSD`, `_CST` and `_CSD` for all 16 processor objects. The two threads of
      a core share a domain. The core of a processor comes from its APIC ID, so the tables are right with 6 and
      with 8 cores.
    - `BC250STB`: the three missing methods, empty. It is a table of its own, so a BIOS that does define them
      only loses this table.
4. It installs both through the firmware's ACPI table protocol.
5. It removes the BIOS's broken idle-state table from the table list. Only a table with the OEM table ID
   `AMD CPU` that names `\_PR.C000` and not `\_PR.P000` is ever removed.
6. It writes what it did to the UEFI variable `Bc250AcpiFix`. The variable lasts until the next restart.
   It also keeps a start log of the last 16 starts in the UEFI variable `Bc250StartLog`, which lasts across
   restarts. Section 15 describes it.
7. It starts the next boot loader. That is the path given in its boot entry, else Windows Boot Manager, else
   Fedora's shim.

If a step fails, the program skips the rest and starts the next boot loader anyway. Nothing is written to the BIOS
flash chip's code, the CMOS or a disk. The tables exist for one boot.

## 4. Building it

No root was needed on the build machine. The tools were downloaded as Ubuntu packages and unpacked into a
folder `toolchain/` outside the repository:

```bash
apt download gnu-efi acpica-tools qemu-system-x86 ovmf-generic   # plus six small libraries QEMU needs
dpkg -x <package>.deb toolchain/<name>
```

```bash
T=/path/to/toolchain
make GNUEFI=$T/gnu-efi/usr                                   # build/bc250-sbl.efi
ACPICA=$T/acpica/usr/bin make test                           # tables against the board's real DSDT
GNUEFI=$T/gnu-efi/usr QEMU=$T/qemu test/qemu.sh              # the program in an emulator
make GNUEFI=$T/gnu-efi/usr board                             # board/bc250-sbl.efi and its checksum
```

With the packages installed system-wide, plain `make`, `make test` and `test/qemu.sh` do the same.

The code is new. The P-state arithmetic follows AMD's public register description. PSWloader's generator was read
and run for comparison, and it gives the same eight frequencies, but its licence (PolyForm Noncommercial) does not
fit, so none of it was copied.

## 5. Testing before it touched the board

**Tables against the real DSDT.** `test/run.sh` builds the tables from the measured register values, decompiles
them with `iasl`, then loads them in `acpiexec` together with the board's own DSDT and evaluates 36 objects. Both
the stock layout (12 processors) and the unlocked layout (16) pass with no error.

**The program in an emulator.** `test/qemu.sh` starts it in QEMU with OVMF. A second small program stands in for
the boot loader and lists the tables it finds. Three cases:

| Case | Expected | Result |
|---|---|---|
| Emulator build, the board's broken table injected | Both tables installed, broken one gone, checksums right | pass |
| Real build on an emulated CPU | "not a BC-250", nothing changed, boot loader still started | pass |
| Program started twice in a row | Tables installed once | pass |

The emulator found two faults that would have hung a real board:

- **GUID comparison.** `CompareGuid` returns "equal = true" in gnu-efi 4 and "equal = 0" in gnu-efi 3. The program
  took the wrong configuration table for the ACPI root and crashed with a page fault. It now compares the bytes
  itself.
- **Entry point.** `efi_main` was declared with the Microsoft calling convention. The gnu-efi start code calls it
  with the System V one. The image handle was garbage, and the program could not find its own disk to start the
  next boot loader.

## 6. Before the fix: the board's state

`bash ~/bc250-sbl/verify.sh`, 1 December 2026, booted normally:

```
BootCurrent: 0001   Boot0001* Fedora  ...\EFI\FEDORA\SHIM.EFI
status variable:    missing
ACPI errors:        24  (Could not resolve symbol [\_PR.C000] ... [\_PR.C00B])
cpufreq:            no cpufreq driver
cpuidle:            no cpuidle states
processors online:  12
PPT (idle desktop): about 56 W, Tctl 47 °C
```

## 7. Putting it on the board

`board/install.sh` copies the program to `EFI\bc250\bc250-sbl.efi` on the EFI partition and adds a UEFI boot entry
named "BC-250 ACPI fix". The entry carries the path of the normal boot loader, `\EFI\FEDORA\SHIM.EFI`.

```bash
sudo bash ~/bc250-sbl/install.sh test --reboot   # use the entry for the next boot only
bash ~/bc250-sbl/verify.sh                       # after the restart
sudo bash ~/bc250-sbl/install.sh persist         # once it works: make it the first entry
sudo bash ~/bc250-sbl/install.sh remove          # take everything out again
```

`test` sets `BootNext`. The boot order itself stays as it was. If the program hangs, switch the board off and on.
It should then boot the normal way.

## 8. After the fix

First boot through the program, 1 December 2026, `sudo bash ~/bc250-sbl/install.sh test --reboot`. The board came
back by itself. `bash ~/bc250-sbl/verify.sh`:

```
BootCurrent: 0000   Boot0000* BC-250 ACPI fix  ...\EFI\bc250\bc250-sbl.efi
BootOrder:   0001,0000                          (unchanged: the entry was used through BootNext)
status variable: version=0.1.0 bc250=1 already=0 pm=1 stub=1 dropped=1 pstates=8 cpus=12 c2=0x414 err=0x0
ACPI: SSDT ... (v02 BC250  BC250PM  00000001 BCFX 00000001)
ACPI: SSDT ... (v02 BC250  BC250STB 00000001 BCFX 00000001)
ACPI errors: 0
cpufreq: driver acpi-cpufreq, governor schedutil
         steps 3200000 2550000 2325000 1960000 1820000 1600000 1271000 800000
cpuidle: driver acpi_idle
         C1: ACPI FFH MWAIT 0x0, latency 1 us
         C2: ACPI IOPORT 0x414, latency 400 us
```

| | Before | After |
|---|---|---|
| ACPI errors in the kernel log | 24 | 0 |
| BIOS table `AMD CPU` in the table list | yes, dropped by the kernel | no |
| Frequency scaling | none | 8 steps, 800 MHz to 3.2 GHz |
| Idle states | none | C1 and C2 |
| Idle cores, measured frequency | about 3490 MHz, all the time | about 780 to 800 MHz |
| One busy core, measured frequency | about 3490 MHz | about 3493 MHz (boost still works) |
| PPT at an idle desktop | about 56 W | about 54 W |

What this shows:

- **The AMI firmware accepts the tables.** The install protocol works, and removing the broken table from the
  table list holds until the kernel reads it.
- **The SMU honours P-state requests on the BC-250.** Idle cores really run at 800 MHz. This is unlike the
  PlayStation 5, where PSWloader found the requests ignored.
- **C2 is used.** After two minutes, processor 0 had spent 141 s in C2, 10 s in C1 and 0.02 s polling.
- **The power saving at idle is small**, 2 to 3 W in a rough reading two minutes after boot. The reading is the
  GPU driver's PPT sensor, not a wall meter.

## Open points

- Windows is tested with 6 cores, with the entry first in the boot order (section 10), and with 8 cores through
  version 0.2.0 (section 11). Still open on Windows: a cold start with the unlock, and an install script. Where the 96 W at idle went: the GPU ran without a driver; with the
  driver the board idles at about 72 W (`notes/gpu-driver-install.md` in bc250-windows-driver).

## 9. With the 8-core unlock

The entry was made permanent with `sudo bash ~/bc250-sbl/install.sh persist` (boot order `0000,0001`). The owner
then applied the 8-core unlock and the CU unlock (38 compute units) with the suite's Linux tools. The unlock
restarts the board warm, and that restart went through the program again. `bash ~/bc250-sbl/verify.sh`:

```
status variable: version=0.1.0 bc250=1 already=0 pm=1 stub=1 dropped=1 pstates=8 cpus=16 c2=0x414 err=0x0
ACPI errors: 0
processors online: 16
cpufreq: acpi-cpufreq, 8 steps, 800 MHz to 3.2 GHz, on all 16 processors
cpuidle: C1 and C2 on all 16 processors
PPT at an idle desktop: about 53 W
```

- The program read 16 processors from the BIOS's MADT of that boot and built the tables for them. No setting
  changed between the 6-core and the 8-core boot.
- The frequency domains match the cores: processors 0-1, 2-3, up to 14-15 each share one, as the kernel's own
  topology says.

## 10. Windows 11

1 December 2026. The board's NVMe was wiped and Windows 11 Pro Insider Preview (build 26320.10022) installed from a
Rufus stick. BIOS P5.00 as before, 6 cores, no GPU driver yet (Microsoft Basic Display Adapter). All steps were run
over OpenSSH from another machine, in an administrator session. Scripts were uploaded as files and run with
`powershell -File`: PowerShell reading a script from standard input skipped a multi-line `try` block without a word.

### Before the fix

`board/verify.ps1` reads the same things as `verify.sh` does on Linux. On plain Windows:

```
BootCurrent: Boot0004   Windows Boot Manager
status variable: missing: this boot did not go through bc250-sbl.efi
ACPI SSDTs Windows loaded: SSD1\AMD\AmdTable, SSDT\AMD\AMD_CPU
processors: 6 cores, 12 threads, nominal 3194 MHz
each processor (event 55): ACPI Idle (C) States (1 state(s)) | Performance state type: None |
                           maximum performance 100 % | minimum performance 100 %
% of maximum frequency: 100 on all 12 threads, all the time.  C2 time: 0 %
```

Windows loads the BIOS's broken `AMD CPU` table without logging an error, and then finds no performance states and
one idle state. The firmware still held the "BC-250 ACPI fix" boot entry of the Linux install. It pointed at the old
EFI partition, which the wipe had removed, so it was dead.

### Putting it on the board

1. **Backup.** `bcdedit /export C:\bc250\backup\bcd-before-acpi.bcd`, and the output of `bcdedit /enum firmware`
   saved beside it.
2. **Copy the program.** Upload to `C:\bc250\`, check the SHA-256, then:

   ```powershell
   mountvol S: /s                                   # mount the EFI partition
   New-Item -ItemType Directory -Force S:\EFI\bc250
   Copy-Item C:\bc250\bc250-sbl.efi S:\EFI\bc250\bc250-sbl.efi
   Get-FileHash S:\EFI\bc250\bc250-sbl.efi          # c29172f2...13de41, the file that ran under Linux
   mountvol S: /d
   ```
3. **Boot entry.** Windows has no `efibootmgr`; `bcdedit` writes UEFI boot entries too:

   ```powershell
   bcdedit /delete '{old-id}'                       # the dead entry of the Linux install
   bcdedit /copy '{bootmgr}' /d 'BC-250 ACPI fix'   # prints the new entry's {id}
   bcdedit /set '{id}' path \EFI\bc250\bc250-sbl.efi
   bcdedit /set '{fwbootmgr}' displayorder '{bootmgr}' '{usb-1}' '{usb-2}' '{id}'   # Windows first, new entry last
   ```

   On this firmware the copy was added at the end of the boot order by itself. The last line sets the order anyway,
   because on other firmware a copied entry can land in front. Firmware order afterwards: `0004,0002,0003,0000`,
   with `0004` Windows Boot Manager and `0000` the new entry.

   An entry made this way carries Windows's own option data, not a boot loader path as the Linux entry does. The
   program ignores options that do not start with a backslash and starts `\EFI\Microsoft\Boot\bootmgfw.efi`, its
   first default.
4. **One boot through the entry.**

   ```powershell
   bcdedit /set '{fwbootmgr}' bootsequence '{id}'   # BootNext: the next boot only
   shutdown /r /t 3
   ```

   The boot order stays as it was. If the program hangs, switch the board off and on. It should then boot Windows
   the normal way.

### After the fix

The board came back by itself; SSH answered about 40 seconds after the restart command. `board/verify.ps1`:

```
BootCurrent: Boot0000   BC-250 ACPI fix
BootOrder:   0004,0002,0003,0000                 (unchanged)      BootNext: not set
status variable: version=0.1.0 bc250=1 already=0 pm=1 stub=1 dropped=1 pstates=8 cpus=12 c2=0x414 err=0x0
ACPI SSDTs Windows loaded: SSD1\BC250_\BC250PM_, SSD2\BC250_\BC250STB, SSDT\AMD\AmdTable
processors: 6 cores, 12 threads, nominal 3200 MHz
each processor (event 55): ACPI Idle (C) States (2 state(s)) | ACPI Performance (P) / Throttle (T) States |
                           maximum performance 100 % | minimum performance 25 %
```

| | Before | After |
|---|---|---|
| BIOS table `AMD CPU` loaded by Windows | yes | no |
| Performance state type | None | ACPI Performance (P) / Throttle (T) States |
| Minimum performance | 100 % | 25 % (800 MHz of 3200 MHz) |
| Idle states | 1 | 2 |
| Idle desktop, "Processor Frequency" counter | 3194 MHz on all threads | 800 MHz on all threads, 1600 MHz in one sample of eight |
| Idle desktop, time in C2 | 0 % | above 99 % |
| Processor-power, ACPI or WHEA warnings and errors in the System log | none | none |

What this shows:

- **Windows accepts the tables.** The same file, byte for byte, works on Linux and on Windows.
- **Windows changes the frequency.** The Balanced plan (minimum processor state 5 %, maximum 100 %) holds idle
  threads at the lowest step.
- **Windows uses C2.**

### Power at the wall

Measured by the owner with a plug-in power meter, the board idle at the Windows desktop, no GPU driver. Both
readings come from one session: the board was shut down fully (`shutdown /s /t 0`, not the Start menu's Fast
Startup shutdown, which would carry the tables of the previous boot along), started cold into plain Windows, read,
restarted through the entry, and read again. Before each reading the load was checked for a minute.

| | Boot | Load | Frequency counter | Idle state in use | Wall power |
|---|---|---|---|---|---|
| Without the fix | `Boot0004`, Windows Boot Manager | under 1 % | 3194 MHz | C1, above 99 % | 95.7 to 96.1 W |
| With the fix | `Boot0000`, BC-250 ACPI fix | under 1 % | 800 MHz, short steps to 3200 MHz | C2, above 99 % | 95.7 to 96.1 W |

**The fix does not lower idle power at the wall on this setup.** The difference, if any, is below what the meter
shows. This fits the Linux result, where the saving was 2 to 3 W on the driver's sensor. Idle power is this high because the GPU runs without a
driver here, so nothing manages its power: with the GPU driver installed the same board idles at 71.2 to 72.0 W
(`notes/gpu-driver-install.md` in bc250-windows-driver). What the fix gives Windows today is correct CPU power tables and
working frequency scaling, not a lower idle power.

The "before" frequency samples of the first survey were taken while Windows was still busy after the install (30 to
70 % load); the samples for the power readings were taken idle in both states.

### Making it permanent

```powershell
bcdedit /set '{fwbootmgr}' displayorder '{id}' /addfirst
shutdown /r /t 3
```

Firmware order afterwards: `0000,0004,0002,0003`. A normal restart, with no `bootsequence` set, went through the
entry: `BootCurrent: Boot0000`, status variable `pm=1 stub=1 dropped=1 pstates=8 cpus=12 err=0x0`.

Where the permanent part lives:

- **The program** is a file on the disk's EFI partition, `\EFI\bc250\bc250-sbl.efi`.
- **The boot entry and the boot order** are UEFI variables in the board's NVRAM.
- **The BIOS** is not changed. Nothing is flashed; the program builds the tables in memory at every boot.

To take it out again: `bcdedit /delete '{id}'`, then delete the folder `\EFI\bc250` on the EFI partition. A BIOS
reset to defaults or a cleared CMOS can also drop the entry; the board then boots plain Windows. If the program
ever hangs with the entry first, choose "Windows Boot Manager" in the BIOS boot menu (not tried on this board).

One thing to know when reading the event log: on this install, events of earlier boots carry times eight hours
ahead of the clock, so a filter on "since this boot" also returns them. `verify.ps1` therefore takes the newest event
of each thread and does not filter on time. Its list of other warnings and errors does filter on time and can
show entries of earlier boots.

## 11. The 8-core unlock in the program (version 0.2.0)

1 December 2026. Written and tested on the build machine, then run on the test board under Windows 11 ("On the
board" below). The cold starts with the switch on are in "The cold start" and "The cold start with 0.2.1" below.

### What it does

The SoC has 8 cores and the BIOS enables 6. The suite's Linux tool `bc250-cores-unlock.sh` (bc250-bazzite,
`apps/cores`) unlocks the other two, and its logic is the one used here:

- The core presence mask is at SMN address `0x5A870`: `0x77` is 6 cores, `0xFF` is all 8.
- SMU queue-3 message `0x98`, with that address as its argument, sets the mask to `0xFF`.
- The new mask takes effect at the next warm restart. A full power off puts `0x77` back.
- A mask other than `0x77` or `0xFF` means cores were very likely switched off for real defects. Never unlock.

On Linux a service does this after every cold boot, when the operating system already runs. `bc250-sbl.efi` does it
before the operating system starts, so it works for Windows too and nothing else uses the SMU at that moment.

### The switch

The unlock runs only when the file `\EFI\bc250\cores.on` exists on the EFI partition, beside the program. The file
may be empty. Without it the program does what version 0.1.0 does and touches neither the SMU nor a restart.
Unlock only a board whose cores passed the suite's core test.

The source of 10 December 2026 reads the core presence mask also without the file. It checks the host bridge first,
then reads the mask until two reads agree, and puts it in the status line, for example `cores=off mask=0x77>0x100`.
It sends nothing to the SMU, stores no guard and does not restart. Win Core Unlock's scan reads the mask there.

### What happens at a boot with the switch on

1. The program checks the board (BC-250 CPU, AMD host bridge) and counts the processors in the BIOS's MADT.
2. It reads the mask until two reads agree.
3. Mask `0xFF` and 16 processors: done, nothing to do.
4. Mask `0x77`: it stores the guard, sends message `0x98`, checks the answer (`0x01`) and reads the mask back. If
   it is `0xFF`, it restarts the board warm. After that restart step 3 applies.
5. Everything else boots with what the BIOS enabled, and sends nothing: a mask that is neither value, a mask that
   cannot be read, no answer from the SMU within 5 seconds, another answer, a mask that did not change.
6. Then the CPU power tables are built as before, for 12 or 16 processors, and the boot loader is started.

A cold boot with the switch on takes one restart more. A restart of a running system takes none.

The warm restart is the one Linux does on this board: the ACPI reset register of the FADT (I/O port `0xCF9`,
value `0x06` on BIOS P5.00). The firmware's own warm reset is the fallback.

### The guard

A board on which the unlock does not take effect must not restart for ever. So the program stores a UEFI variable,
`Bc250CoresGuard`, before it restarts, and removes it when it finds the cores up. While the guard exists, the
program neither sends to the SMU nor restarts: it boots with 6 cores. This is the script's reboot guard.

- The guard is the one thing this program ever stores: one byte in the board's variable store (NVRAM), written at
  a cold boot and removed about ten seconds later. If it cannot be stored, the program does not restart.
- To clear a guard that stayed: delete `cores.on`, start the board once, put the file back.
- `board/verify.ps1` shows whether the guard is set.

### The status line

The status variable has six more fields (five in version 0.2.0, `found` since 0.2.1), for example after a
successful unlock:

```
... err=0x0 cores=already mask=0xFF>0x100 smu=0x100 guard=0 found=1
```

| Field | Meaning |
|---|---|
| `cores` | `off` no `cores.on`; `already` all cores up; `applied` mask set, restart asked; `restart` mask was `0xFF`, restart asked; `guard` stopped by the guard; `refused` mask neither `0x77` nor `0xFF`; `readfail`; `timeout`; `smuerr`; `notset`; `noboard` |
| `mask` | The mask before and after the message. `0x100` means not read |
| `smu` | The SMU's answer. `0x100` means nothing sent or no answer |
| `guard` | 1 = the guard is stored, -1 = it could not be stored |
| `found` | 1 = the guard was stored when this boot began (version 0.2.1 and later) |

The status of the boot that sent the message is lost with the restart. The boot after it reports `already`, and
`found` tells the two kinds of `already` apart:

| Status | What happened |
|---|---|
| `cores=already guard=0 found=1` | The boot before this one set the mask and restarted; this boot found the cores up and removed the guard. The unlock ran in this power cycle |
| `cores=already guard=0 found=0` | The cores were up and no guard was stored: a restart of a board that was unlocked earlier in this power cycle |
| `cores=guard guard=1 found=1` | An earlier boot restarted for the unlock and the cores are still not up: nothing sent, guard kept |
| `cores=off guard=0 found=1` | `cores.on` is gone and the guard of an earlier unlock was removed |
| `cores=off mask=0x77>0x100` | No `cores.on`, so the mask was only read. Here it shows the 6 stock cores. Since the source of 10 December 2026 |

### Tests

| Test | What it shows | Result |
|---|---|---|
| `test/cores_test.c`, part of `make test` | The decision against a simulated SMU: 15 board states and 3 whole boot sequences. One message at most, the mailbox written in the right order, no restart without the guard, no write at all when the mask is not `0x77` | 18 of 18 pass |
| `test/qemu.sh`, the three old cases | Without `cores.on` nothing of the unlock runs, status `cores=off` | pass |
| `unlock-works` | Stand-in SMU, real restart of the virtual machine: one message, one restart, 16 processors, guard removed | pass |
| `unlock-never-up` | The mask is `0xFF` but the cores stay away: one restart, then it boots, guard kept | pass |
| `unlock-loses-mask` | The restart is a full reset and the mask is `0x77` again: no second message, no second restart | pass |
| `unlock-off`, `unlock-on-again` | Deleting `cores.on` removes the guard; with the file back it tries once more | pass |
| `unlock-warm-again` (0.2.1) | A later start with the cores up and no guard: no message, no restart, `found=0` | pass |
| `unlock-not-bc250` | The real build on another machine with `cores.on` present: no port touched, no restart | pass |
| `emu`, `unlock-off`, `unlock-off-unlocked` (10 December 2026) | Without `cores.on` the mask is only read. It reads `0x77`, and `0xFF` after an unlock and a warm restart. No message, no guard, no restart | pass |

What these tests cannot show: the real SMU and the real restart. The emulator has neither; its SMU is a stand-in in
the emulator build.

### On the board

1 December 2026, the test board with Windows 11 and the GPU driver (`notes/gpu-driver-install.md` in bc250-windows-driver). Version 0.1.0
stayed the first boot entry the whole time. Version 0.2.0 (SHA-256 `3170f53e...57ef`) went beside it as
`\EFI\bc250\bc250-sbl-test.efi` with a boot entry of its own, last in the order, and was started for single boots
with `bcdedit /set '{fwbootmgr}' bootsequence '{id}'`.

| Step | What ran | Result (`board/verify.ps1`) |
|---|---|---|
| 1. Without `cores.on` | 0.2.0 | `version=0.2.0 ... cpus=12 ... err=0x0 cores=off mask=0x100>0x100 smu=0x100 guard=0`. The same tables as 0.1.0, 12 threads |
| 2. `cores.on` created, restart | 0.2.0 sent the message and restarted the board; the boot after that restart went through 0.1.0, the first entry | 8 cores, 16 threads. `version=0.1.0 ... cpus=16 ... err=0x0`. P/T states and two idle states on all 16. Guard still set, as 0.1.0 does not know it |
| 3. Restart through 0.2.0 again | 0.2.0 | `version=0.2.0 ... cpus=16 ... cores=already mask=0xFF>0x100 smu=0x100 guard=0`: mask `0xFF`, all cores up, guard removed |

What this shows:

- **The mask survives this program's restart** (the ACPI reset register), and the cores come up after it.
- **The SMU accepts the message before an operating system runs.**
- **Windows takes 16 processors** with the tables built for them, and the GPU driver starts as before
  (`starts 0 unconfirmed`).
- From the restart command to Windows answering again, step 2 took 56 seconds, with the extra restart in it. Steps
  1 and 3 took 45 and 42 seconds.

Not seen, because the board restarts without anybody reading the screen: the program's own lines of step 2, and
with them what the mailbox's response register held before the message.

After these steps 0.2.0 took the place of 0.1.0: the file `\EFI\bc250\bc250-sbl.efi` was overwritten with 0.2.0
(checksum checked on the EFI partition, 0.1.0 kept in `C:\bc250`), so the first boot entry needed no change. A
restart went through it (`version=0.2.0 ... cpus=16 ... cores=already ... guard=0`). Then the test entry and the
test file were removed.

### The cold start

Same evening. The board was shut down (`shutdown /s /t 0`), the owner took the power away completely and switched
it on again. Result when Windows answered:

```
BootCurrent: Boot0000   BC-250 ACPI fix          BootOrder: 0000,0004
version=0.2.0 ... cpus=16 ... err=0x0 cores=already mask=0xFF>0x100 smu=0x100 guard=0
core unlock guard: not set
cores 8, threads 16
```

- **Seen:** 8 cores and the guard gone after a full power off. The owner saw text at the start, too short to read,
  and the fans at full speed for a while. The firmware's two entries for the USB stick were gone from the boot
  order, as after a loss of power.
- **Inferred, not seen:** that the first start sent the message and restarted. A full power off puts the mask back
  to `0x77` (known from the Linux tool), so 8 cores afterward mean the program unlocked again. The status line
  cannot say so: it describes the last boot only, and that boot found the cores up.
- **Power at the wall** (the owner's meter): 84 W during the start, then 74.3 to 74.6 W. That is not an idle
  reading: a Windows service used one full processor thread at the time (`notes/gpu-driver-install.md` in bc250-windows-driver).

### The cold start with 0.2.1

10 December 2026, after the board's new Windows install. Version 0.2.1 (SHA-256 `068df305...7bc1`) went on the board
with `install.ps1 test`, `persist` and `cores-on`. The owner shut Windows down, took the power away completely and switched
it on again. Windows logged no shutdown event before that start, and reported the end as unexpected (events 41 and
6008). Result of `install.ps1 status` when Windows answered:

```
version=0.2.1 ... cpus=16 ... err=0x0 cores=already mask=0xFF>0x100 smu=0x100 guard=0 found=1
core unlock guard: not set
cores 8, threads 16
```

- **Seen:** `found=1`. The guard was stored when this boot began, so the start before it sent the message and
  restarted. The unlock ran in this power cycle.
- **Seen:** the GPU driver kept its desktop path. `EnableGpuPresentBlit` and `EnableCddDwmInterop` were 1, and no
  closing reason was recorded.

Still to do:
- With 8 cores and an idle board (load 0.1 %, nobody logged on, about 69 W on the meter) Windows' counter
  "Processor Frequency" read 3200 MHz in all 20 samples, 8 minutes after the start. With 6 cores it fell to
  800 MHz. The time in C2 was above 99 % in both cases. Not looked into.
- The GPU driver's own tool says `mask 0x77 in force` while Windows has 16 processors, and it cannot read the SMU's
  metrics table since the unlock (`notes/gpu-driver-install.md` in bc250-windows-driver).

## 12. The install script for Windows (`board/install.ps1`)

2 December 2026. The steps of sections 10 and 11 as one script, the counterpart of `board/install.sh`.
It was written while the board was switched off. The owner ran it on the board later, before the board's new
Windows install of 9 December 2026. The board then ran with 8 cores and 16 threads.

| Command | What it does |
|---|---|
| `install.ps1 test [-Restart]` | Checks `bc250-sbl.efi` against its `.sha256`, copies it to the EFI partition as `\EFI\bc250\bc250-sbl-test.efi`, makes the entry "BC-250 ACPI fix (test)" at the end of the boot order and sets it for the next start only |
| `install.ps1 persist [-Force]` | Copies the program to `\EFI\bc250\bc250-sbl.efi`, keeps a different version that was there as `bc250-sbl-previous.efi`, puts the entry "BC-250 ACPI fix" first in the boot order, and removes the test entry and the test file. It turns on Windows' boot option `highestmode` when it is off, and records that in `\EFI\bc250\highestmode.set` |
| `install.ps1 cores-on`, `cores-off` | Creates or deletes `\EFI\bc250\cores.on` |
| `install.ps1 keys <folder>`, `keys-remove` | Copies the keys of the Secure Boot answer to `\EFI\bc250\keys`, or deletes them (section 16) |
| `install.ps1 secure-once`, `secure-on`, `secure-off` | Creates `\EFI\bc250\secure.once` or `secure.on`, or deletes both (section 16) |
| `install.ps1 policy <file>`, `policy-remove` | Copies a signed Windows policy to the EFI partition, or deletes the ones it placed (section 16) |
| `install.ps1 status` | Shows the entries, the boot order, the files on the EFI partition with their checksums, the status line, the guard and `highestmode`. Changes nothing |
| `install.ps1 remove` | Deletes both entries, the script's own files in `\EFI\bc250` and the guard variable. The folder goes only when it is empty. It turns `highestmode` off when `highestmode.set` says `persist` turned it on |

How it differs from `install.sh`, and why:

- **The test runs from a file and an entry of its own.** `install.sh test` overwrites the installed program. On a
  board where an older version is already first in the boot order, that would put the new version in every start
  before it has run once. This is how version 0.2.0 was tried on the board by hand (section 11).
- **`persist` checks that the test happened.** It reads the firmware's `BootCurrent` and the status variable: the
  present start must have gone through the test entry, the test file on the EFI partition must be the file being
  installed, and the status must say `bc250=1` and `err=0x0`. `-Force` skips the check.
- **It does not look at `bcdedit`'s labels.** `bcdedit` translates `identifier`, `displayorder` and the rest with
  the language of Windows. The script reads the layout instead: the first element of a block is its identifier,
  the second element of `{fwbootmgr}` is the boot order. The hand-made scripts of section 10 looked for the English
  word `timeout`.
- **It stops before changing anything** when the firmware's own Secure Boot is on (the program is not signed, the
  firmware would not start it), and when BitLocker protects the system drive (a changed boot path can ask for the recovery key;
  `-Force` goes on).
- **`highestmode` with the fix.** The owner turned it on by hand on 9 December 2026 (`bcdedit /set
  "{globalsettings}" highestmode on`). Before it, the desktop had one size and one refresh rate. After it, the
  driver offered 14 modes up to 3840x2160 (Board Test's test 72). The script reads the option through WMI's BCD
  classes, as the boolean 0x16000054 of `{globalsettings}`, because `bcdedit` translates its values. `remove`
  leaves alone a `highestmode` that was on before `persist`.
- **A backup first.** Every command that changes something exports the boot configuration to `C:\bc250\backup`
  (`bcdedit /export`) and saves the list of firmware entries beside it.
- **A log.** Every command writes what it prints to `C:\bc250\logs\install-<command>-<time>.log`, the red error
  lines too. A command with `-Restart` leaves its output readable after the restart. The log leaves out the header
  that names the user and the machine, and puts `<user>` in place of the user's name.

Tested so far:

| Test | What it shows | Result |
|---|---|---|
| Windows PowerShell 5.1 parser | The script has no syntax errors | pass |
| `test\install_test.ps1`, 13 checks | Reading `bcdedit`'s output: English, translated labels, a boot order of one entry, no boot order, an entry for the next start, the entry and the test entry told apart | 13 of 13 pass |
| The parser on the board's own listing of 1 December | 5 blocks, the boot order of 4 entries, the entry "BC-250 ACPI fix" with its path | as recorded in section 10 |

| The owner's install on the board, before 9 December 2026 | The script installs the program, and the board starts through it | 8 cores and 16 threads |

| `test\install_test.ps1`, 112 checks, 24 December 2026 | The above, the start log and the Secure Boot answer. For the answer: reading a key file and the reasons to refuse. The keys, the switches and the policy are placed and removed in a folder that stands in for the EFI partition | 112 of 112 pass |
| Five faults put into the script on purpose, 24 December 2026 | The checks catch a wrong key file check, a missing guard of `secure-on`, a `dbx.esl` left behind, Windows' copy of the policy left behind, and a wrong signed-policy check | each fault fails 1 to 3 checks |

Not run on a board yet: the `highestmode` step of `persist`, `remove` and `status`, added on 9 December 2026.
The commands of the Secure Boot answer, added on 24 December 2026, have not run on a board either.

Since 24 December 2026 the stop for Secure Boot tells the firmware's own Secure Boot from the answer of this
program. Before that, the script would have refused every command with the answer on, `secure-off` and `remove`
included: the undo would have been locked out. The script reads the variable `Bc250Secure`: with `state=on` it
goes on.

## 13. The picture sizes of the firmware (version 0.2.1, read only)

2 December 2026. On the owner's TV the BIOS starts with a 1024x768 picture stretched onto a 2560x1440 signal, and
the GPU driver for Windows keeps what the firmware set (`notes/gpu-driver-install.md` in bc250-windows-driver). The first question is
whether this BIOS offers a larger picture for this screen at all. The program now asks and records the answer; it
sets nothing.

- It asks the firmware's graphics output protocol (GOP) for its list of modes (`QueryMode`) and stores the answer
  as text in the variable `Bc250Gop`, beside the status variable: `cur=1024x768 modes=640x480,800x600,1024x768`,
  or `none` when the firmware has no graphics output.
- `board/verify.ps1` and `install.ps1 status` show it.
- Tested in QEMU (`test/qemu.sh`, case `gop`): without a graphics card `none`; with one a list of 30 sizes in which
  the size in use is one of those offered. **Not run on the board yet.**

What the answer decides: if the list has larger sizes, the program can switch to one before
Windows starts, or Windows' own boot option `highestmode` can. If 1024x768 is the largest, neither can help.

## 14. The VRAM split in the program

9 December 2026. Written and tested on the build machine and in QEMU. **Not run on the board yet.**

### Why before Windows starts

The firmware reads the VRAM split from a memory block in the CMOS at every start. BC-250 Memory Manager in the
bc250-bazzite suite writes that block from Linux through `/dev/port`. Windows lets no ordinary program reach the
CMOS ports. The program runs before Windows, where it reaches I/O ports as it does for the core unlock.

### The block

The logic is the one of `vram_manager/cmos.py` in bc250-bazzite, ported to C in `src/bc250_cmos.h`:

- CMOS bank 2, index port `0x72`, data port `0x73`, offsets `0x90` to `0xAB`, 28 bytes.
- `0x90` signature, `0x94` checksum of the bytes `0x96` to `0xAB`, `0xAA` UMA_SIZE in MB.
- The block is trusted only with a known signature, a matching checksum and every value in range.
- The program writes the whole block from `0x90` up, with the Linux tool's signature, the new split and a new checksum.
- Nothing outside `0x90` to `0xAB` is ever written.

One step is new. When the new block does not read back, the program writes the old block again. Nobody sits at a
terminal before Windows starts to repair it.

### The request

`install.ps1 vram <MB>` writes the number into `\EFI\bc250\vram.mb`. At a start the program:

1. checks the board, and reads the split in the CMOS for the status line,
2. reads `vram.mb` and deletes it. When deleting fails, it touches nothing,
3. checks the number and the block, and writes the block when both are good,
4. writes the outcome to `\EFI\bc250\vram.txt`,
5. restarts once, warm, when the block was written. The restart is the one of the core unlock.

The program deletes the request before it writes the block. So it cannot restart twice for one request. The split comes before
the core unlock. With both, a start takes two restarts.

The outcome in `vram.txt` is one line, for example:

```
version=... vram=set request=512 before=6144 after=512 sig=0x4C424124 block=2441424c... now=41504342...
```

`vram` is `set`, `already`, `badrequest`, `untrusted`, `notset` or `broken`. With `notset` the old block went back.
With `broken` the old block did not read back either. `block` is the block before, `now` the block after. The status line has two more fields, `vram` and
`uma`, the split in the CMOS at this start.

### Tests

- `test/cmos_test.c` runs the decision against the bank of the owner's board, recorded under Bazzite. The 512 MB
  block it writes is byte for byte the one `cmos.py` writes.
- `test/qemu.sh`, cases `vram-*`, runs the program through real restarts of a virtual machine, with a stand-in
  for the CMOS. The cases are set, asked again, asked wrongly, a block that does not stick, together with the core
  unlock, and a machine that is no BC-250.
- These cases use a FAT image as the EFI partition. QEMU's folder disk (`fat:rw`) gives a file made after a
  delete the size of the deleted file.

### On the board

To do: `install.ps1 vram 512`, restart, then `install.ps1 status` and Board Test (issue 117 of Nexus Improvements).

## 15. The start log

The status line `Bc250AcpiFix` lasts for one start. A start that crashes before Windows leaves no status line. So the
program also keeps a start log in the UEFI variable `Bc250StartLog`. The variable lasts across restarts and power
offs. It holds the last 16 starts, 392 bytes in all. `src/bc250_startlog.h` defines it.

Each start gets a record with a number one higher than the start before it. The record holds the time of the BIOS
clock and the step the start reached:

| Step | Meaning |
|---|---|
| began, went no further | the program started, and nothing after it was recorded |
| cores done, went no further | the VRAM split and the core unlock ended without a restart of their own |
| restarted the board itself | the program restarted the board, for the core unlock or the VRAM split |
| started Windows | the tables are done and the next boot loader starts |

The program writes the record when a start begins and again after each step. So a start that crashed shows the last
step it reached. A start that never reached the program has no record. The numbers show no gap then, because each start
counts on from the newest record. Only the times show it.

The record also holds the core unlock's verdict, the core mask before and after, the SMU's answer and the number of
processor threads the firmware started. Two flags say whether the guard was found and whether it is stored now.

`install.ps1 status` shows the log, oldest start first. Below it, it lists the restarts that hung before the program. For
those it compares the log with Windows' own. Windows notes when it closes for a restart, as event 109 of Kernel-Power
with action 5. When the next start in the log comes more than two minutes later, the restart is listed. A stay in the
BIOS setup looks the same. The log cannot say what hung: Windows' last step, a driver, the reset or the BIOS. `install.ps1 remove` deletes the variable. The program writes
the variable three times in a start, and four times in a start that restarts the board. On a machine that is no
BC-250 it writes nothing.

## 16. Secure Boot for a BIOS without it

The board's goal under Windows is to run our own graphics driver. Windows loads a kernel driver that is not signed
by Microsoft only in test mode, and test mode turns other things off and shows a watermark. The way to load our
driver with test mode off is an App Control for Business policy with Custom Kernel Signers: a signed policy on the
EFI partition that names our driver's certificate as one Windows may trust for kernel code. That policy is honoured
only when Secure Boot is on. The board's BIOS P5.00 has no Secure Boot at all. This program, which already runs
before Windows, gives Windows the Secure Boot state the BIOS does not have.

It was proven in a virtual machine on 23-12-2026 that, with such a policy and Secure Boot on, Windows loads our
driver with test mode off, and refuses the same file signed by a stranger (TEST-MODE-OFF-NOTES.md). That machine
had real Secure Boot in its firmware. The board does not, so the program supplies it.

### The version

The program with the Secure Boot answer is version 0.3.0. Its first build, of 23-12-2026, still said 0.2.2, like
the program before it. A status line could then not tell the two apart. That was found on the board on 24-12-2026,
at the first start through the new program. The proof that day was the file: the new one holds the names
`secure.on`, `secure.once` and `Bc250Secure`, and the old one holds none of them.

The test `tools/tests/test_sbl_version.py` now fails when the program in `board/` does not say the version of
`src/main.c`. It also fails when a program with the answer says a version below 0.3.0.

### The two pieces

- **The signature check** (`src/bc250_verify.h`). Reads the next boot loader's Authenticode signature and checks
  it against the `db` and `dbx` on the EFI partition, the way UEFI Secure Boot does: the PE/COFF hash, PKCS #7,
  X.509, PKCS #1 v1.5 and the EFI signature lists, by the public specifications. Only SHA-256 and RSA of 2048 to
  4096 bits, what Windows' boot manager uses; anything else is refused. The certificate dates are not looked at,
  as in Secure Boot. Plain C, so `test/verify_test.c` runs it on the host.
- **The answer** (`src/bc250_sbhook.c`). A small block of position-independent code, under a page, that the
  program leaves in runtime memory. It stands in front of the firmware's `GetVariable` and `SetVariable`:
  `SecureBoot` is 1, `SetupMode` is 0, and `PK`, `KEK`, `db` and `dbx` come from the files; a write to any
  of those is refused; every other variable passes to the firmware unchanged. It registers for the address change
  the operating system makes, so it keeps working once Windows runs. The block has no data of its own and uses only
  general registers, so it survives being moved. `test/sbhook_test.c` calls it on the host, before and after the
  move.

### What a start does (step 5b)

Only on a BC-250, and only when `secure.on` or `secure.once` is present. `secure.once` is deleted first, so it
is used once. If the firmware has its own `SecureBoot` variable, the program leaves everything alone. Otherwise it
reads `keys\pk.esl`, `kek.esl`, `db.esl` and, if present, `dbx.esl`. When the next boot loader's signature
checks out against `db`/`dbx`, the program puts the answer block in runtime memory, points `GetVariable` and
`SetVariable` at it, and starts that boot loader from the bytes it checked. The outcome is in the variable
`Bc250Secure`.

### What it changes, and what stops working

Windows sees Secure Boot on and loads the driver its policy allows, test mode off. While the block is in place, the
operating system cannot change `PK`, `KEK`, `db` or `dbx`; other variables are untouched. This is not a guard
against tampering: nothing checks this program, so it meets Windows' requirement rather than protecting the boot.
Microsoft's rule holds too: once the policy is active, removing it without a replacement signed by the same key
stops Windows from starting. The way back is to delete `secure.on`, so the board reports no Secure Boot again and
Windows starts, and then to remove the policy. The signing key must be kept safe, with a backup.

### Tests

- `test/sbhook_test.c`: the answer block answers `SecureBoot`, `PK`, `KEK`, `db` and `dbx`, gives the size
  for a small buffer, refuses writes, passes other names and writes to the firmware, and does all of this again
  after the address move, read-only.
- `test/verify_run.sh` with `test/make_fixtures.py`: the signature check against the real Windows boot files
  `bootmgfw.efi` and `bootmgfw_EX.efi`, which are signed through two different Microsoft chains. It accepts each
  by its own leaf certificate in `db` and by the certificate a step up the chain, tells the two chains apart,
  refuses a file whose certificate or hash is in `dbx`, catches a flipped byte, and lets no damaged copy of three
  thousand pass. The boot files are Microsoft's and not in the repository; the README says how to copy them.

### The installer part (`board/install.ps1`, 24 December 2026)

The keys, the switches and the Windows policy are placed by the install script, each with a log and an undo. The
README has the table of the commands. What each one guards against:

- **`keys`** reads every file the way the program does (`bc250_esl_count`): lists of whole signatures, one key
  in `pk.esl`, at least one in `kek.esl` and `db.esl`. A set the program would answer with `nokeys` is
  refused before the first file is copied. The set is copied as one: a `dbx.esl` of the old set goes when the new
  set has none.
- **`secure-once`** is the trial. The program deletes the switch before it uses it, so a start that fails is
  followed by a start without the answer.
- **`secure-on`** asks for proof of that trial: the variable `Bc250Secure` of the present start must say
  `state=on`.
- **`policy`** takes only a signed policy, named after its identifier. It keeps a list of what it placed, so
  `policy-remove` never touches a policy of Windows itself.
- **`policy-remove`** refuses while the answer is on or asked for. With Secure Boot on, Windows does not start
  without a signed policy it has taken. The order back is `secure-off`, a restart, `policy-remove`.
- **`status`** shows Secure Boot as Windows reads it, the outcome of the present start and the switches. It lists
  the keys with the number of signatures in each. It shows the placed policy on the EFI partition and Windows' own
  copy of it.

Not in the script: making the keys and signing the policy. That is done on the build computer, and the private keys
never come to the board.

### The keys and the policy (`tools/secure-keys.ps1`, 24 December 2026)

One script on the build computer makes the two keys, the three key lists and the signed policy. The README has its
commands. The choices behind it:

- **The keys live where the driver's signing key lives.** They are certificates in the user's certificate store,
  with a backup as `.pfx` files under a password. The script makes a key once and never again. A second PK or KEK
  would not match a policy that a board has taken.
- **No key in a repository.** The key folder and the backup folder are refused when a `.git` folder lies above
  them.
- **Microsoft's certificates come from Windows itself.** The boot manager of the board is checked against
  `db.esl`. Its two signing certificates are inside the signatures of `bootmgfw.efi` and `bootmgfw_EX.efi` of
  any Windows 11. The script takes them from there and accepts only the two thumbprints it names.
- **The policy is the one of the virtual machine.** Compared line by line with the policy that worked there, only
  the version, the name of the KEK and the date differ.
- **One identifier, a counting version.** A later policy, for a new driver certificate, replaces the first one
  under the same identifier.
- **A backup before a board.** The command `status` says "ready for the board" only when four things are there.
  They are the keys, the lists, a policy for the present driver certificate and a recorded backup of the keys.

The key lists differ from the virtual machine's in two points. There, Microsoft's key exchange keys stood beside
ours in `KEK`, and our KEK and Microsoft's third-party certificate stood in `db` too. Here `kek.esl` holds our
KEK only, and `db.esl` the two boot certificates only. Microsoft asks for our key in `PK` or `KEK`, and the
program lets nobody write the lists anyway. Whether Windows minds the difference is not tested.

Tested on the build computer, 24 December 2026:

| Test | What it shows | Result |
|---|---|---|
| `test\secure-keys_test.ps1`, 57 checks | The whole way with keys of its own: the keys made once, the lists, the policy and its second version, the backup read back, every refusal. The files are read back with the functions of `board\install.ps1` | 57 of 57 pass |
| Six faults put into the script on purpose | The checks catch wrong sizes in a list and a missing repository guard. In the policy they catch a kept user mode part, a new identifier at each run, an unsigned file for the board and a missing bundle check | each fault fails 1 to 8 checks |
| `test/verify_test.c` on Linux, with the script's `db.esl` | The signature check of `bc250-sbl.efi` accepts `bootmgfw.efi` and `bootmgfw_EX.efi` of the build computer against it, and refuses both against `kek.esl` alone | 4 of 4 as expected |

Not done yet: the real keys. They are made once, by the owner's go, with a backup right after.

### On the board

Started on 24-12-2026. The owner decided on 23-12-2026 that this is tested on the board itself, not in a virtual machine.
The order there: the new program through `test` and `persist`, then `keys`, `secure-once` and a restart,
`status`, then `policy`, `secure-on`, and the reset of Windows. The open question only the board can answer
is whether the answer block is read by Windows the same way a real firmware's Secure Boot would be.
A start with `secure-once` answers it.

24-12-2026, Windows 11 Pro build 26300 on the board: the build of 23-12-2026 went through `test` and `persist`.
The start through the test entry gave `bc250=1 ... cpus=16 ... err=0x0 cores=already`, and `verify.ps1` found both
tables loaded. The board had the program under its old file name, `bc250acpi.efi`. `persist` pointed the boot entry
that was there to `bc250-sbl.efi`. The old file and `bc250acpi-previous.efi` stay on the EFI partition, unused:
no command of the installer deletes them yet.
