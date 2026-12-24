<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

![Placeholder for this page's icon](images/placeholder-icon.svg){ .page-icon }

# Board tests

A test that freezes the board or stops a start leaves little behind by itself.
Six scripts keep a record, bring the picture back, prove what `remove` leaves, or save the board before a reset.
None of them is part of the install.

| Script | Where it is | Where it runs |
| --- | --- | --- |
| `freeze-watch.ps1` | `tools\board` in the repository | another PC, over the network |
| `restart-log.ps1` | the bundle's `board` folder | the board, in an administrator PowerShell |
| `refresh-test.ps1` | the bundle's `board` folder | the board, over SSH from another PC |
| `footprint.ps1` | the bundle's `board` folder | the board, in an administrator PowerShell |
| `capture.ps1` | the bundle's `board` folder | the board, in an administrator PowerShell |
| `reset-kit.ps1` | the bundle's `board` folder | the board, in an administrator PowerShell |

## Watch the board from another PC

A test that may freeze the board needs a record that survives the freeze. `freeze-watch.ps1` runs on another PC and
watches the board over the network. Copy it there and run it in Windows PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File freeze-watch.ps1 -Board <address> -User <account>
```

It writes two files in the current folder, or in the folder `-Folder` names:

| File | What it holds |
| --- | --- |
| `freeze-watch-<time>-port.log` | Each second, whether the board's SSH port 22 answered |
| `freeze-watch-<time>-driver.log` | Each second, the board's time and the driver's readings from `bc250kmd_cli telemetry` |

The driver's readings are the GPU clock, load, temperature and power, the fan and the VRAM in use.
Each line is on the disk at once.

The script checks port 22 and not a ping, because the board's firewall can answer no ping.
A frozen board ends the SSH session within about 6 seconds. The script then writes that down.
It connects again every 5 seconds, so the start after the freeze is recorded too. Ctrl+C stops it.

The board needs its SSH server and the driver. The readings need no administrator rights.
With a password, the script asks for it at each connection. With an SSH key, it runs unattended.

## Save the driver's log at each restart

The driver keeps its log in memory. A start loses the lines of the run before it.
So a crash during a restart leaves nothing behind.
`restart-log.ps1` saves the log to disk with a scheduled task, `bc250 restart log`.
Run it once in an administrator PowerShell on the board, in the bundle's `board` folder:

```powershell
powershell -ExecutionPolicy Bypass -File restart-log.ps1 install
```

The task runs as SYSTEM at two moments:

- when a restart or shutdown begins, through event 1074 in Windows' System log
- 90 seconds after each start

Each run writes one file to `C:\ProgramData\bc250-windows-driver\restart-log`.
Its name holds the time and the moment, `restart` or `after-start`.
The file holds the output of `bc250kmd_cli health read`, `log summary` and `log`.
The file after a start shows the driver's `previous-end` value, which tells how the run before it ended.

A restart within about 35 seconds of a start can leave no file. On the test board two such restarts left none.

| Command | What it does |
| --- | --- |
| `status` | Shows the task, its last run and the saved files |
| `remove` | Removes the task and its copy of the script. The saved files stay until you delete them |

The task stays when you remove the driver. Run `restart-log.ps1 remove` first when you want it gone too.

## Bring the picture back with a refresh rate switch

A new display mode makes the driver set up the DisplayPort link again.
When the screen gets no signal, `refresh-test.ps1` switches to another refresh rate for 4 seconds and back.
Run it over SSH from another PC, in the bundle's `board` folder on the board:

```powershell
powershell -ExecutionPolicy Bypass -File refresh-test.ps1 status
powershell -ExecutionPolicy Bypass -File refresh-test.ps1 switch
```

| Command | What it does |
| --- | --- |
| `status` | Shows the GPU's state, the display's name and who is signed in |
| `modes` | Lists the current mode and the modes Windows offers |
| `switch` | Switches to the nearest other refresh rate at the same size, then back |
| `restart-gpu` | Restarts the GPU device, then lists the modes |

`switch -Hz 50` picks the rate. `switch -Seconds 8` keeps it longer.
The switch is not saved, so a restart brings back the saved mode.

Windows changes the mode only for a program in the desktop session.
So `modes` and `switch` run through a one-time scheduled task in the signed-in user's session.
At the sign-in screen, sign in first, also when the screen shows nothing.

A start can give Windows none of the screen's modes. Then `modes` lists only 640x480, and `switch` finds no other rate.
`restart-gpu` makes the driver look for the screen again. It needs an administrator.
With more than one GPU, pick one with `-Device` and its instance ID. The other commands need no administrator rights.

Each run adds its lines to `%LOCALAPPDATA%\bc250-windows-driver\refresh-test\refresh-test.log` and shows them.

## Prove that remove leaves nothing

`footprint.ps1` takes a picture of everything on the board where a driver install can leave something:

- the registry of the computer and of every account
- the files in `C:\ProgramData`, `C:\Program Files`, the driver store, `System32`, `SysWOW64`, the `Temp` folders
  and every account's `AppData`
- the scheduled tasks, the services, the devices with their drivers, the driver packages and the certificates
- the computer's variables, the PATH among them, and the start options

Take a picture on a clean board, install the driver, use it, remove it, restart, and take a second picture.
Then compare the two. Run it in an administrator PowerShell, in the bundle's `board` folder:

```powershell
powershell -ExecutionPolicy Bypass -File footprint.ps1 take before
powershell -ExecutionPolicy Bypass -File footprint.ps1 take after
powershell -ExecutionPolicy Bypass -File footprint.ps1 compare before after
```

Each picture goes into a folder `footprint-<name>` beside the script. The comparison lists every line that is in
one picture and not in the other, in `footprint-before-after.txt`. Windows changes some things by itself between two
pictures, such as its own logs and caches. Every other line is something the install left behind.

A picture holds the whole registry, with the names and settings of the board. Read it before you share it.

## Capture the board's state at each step

A test with several steps needs a record of each step, also of a step that failed.
`capture.ps1` saves what the board says in a folder of its own. It changes nothing on the board.

Run it before the first step and after each step, in an administrator PowerShell, in the bundle's `board` folder:

```powershell
powershell -ExecutionPolicy Bypass -File capture.ps1 before
powershell -ExecutionPolicy Bypass -File capture.ps1 after-step-1
```

Each run writes a folder `<time>-<name>` in `C:\bc250\capture`. Three switches change a run:

- With `-Folder`, the folders go to another place.
- With `-Hours`, the script reads the event logs further back than its 24 hours.
- With `-Reset`, it also copies the logs that Reset this PC leaves behind.

A capture holds:

| File | What it holds |
| --- | --- |
| `summary.txt` | the main readings, and the list of what was not read |
| `firmware-variables.txt`, `start-log.txt` | the Secure Boot variables and what sbl wrote at this start |
| `bcdedit-*.txt` | Windows' boot configuration and the firmware's boot entries |
| `citool-policies.txt`, `policy-and-efi-files.txt` | the code integrity policies, and the files on the EFI partition with their SHA-256 |
| `events-*.txt` and `.evtx` | the events of code integrity, of the system and of the start |
| `display.txt`, `driver-*.txt`, `certificates.txt` | the GPU, the driver with its log, the driver packages and our certificates |
| `programs.txt`, `tasks-and-services.txt` | the installed programs, the scheduled tasks and the services |
| `capture.json` | the list of every file |

A reading that fails is written down with its reason, and the capture goes on.
The script reads the EFI partition by its volume name, so the partition gets no drive letter.

A capture holds names and settings of the board. Read it before you share it.

## Save the board before a reset

Reset this PC removes the programs and their data, also with "Keep my files".
`reset-kit.ps1` saves that data to another drive first. It starts the reset itself, and it puts the SSH server back afterward.

Before the reset, in an administrator PowerShell, in the bundle's `board` folder:

```powershell
powershell -ExecutionPolicy Bypass -File reset-kit.ps1 save E:\bc250-reset
```

The run writes a folder `<time>-before-reset` there. It refuses a folder on the drive of Windows.
It changes nothing on the board.

| In the saved folder | What it holds |
| --- | --- |
| `driver-library`, `driver-settings`, `driver-data` | the three folders of the driver in `C:\ProgramData` |
| `bc250` | `C:\bc250`, with its logs, backups and captures |
| `suite-data`, `suite-settings` | the suite's folders in `%LOCALAPPDATA%` and `%APPDATA%` |
| `ssh-server`, `ssh-user` | `C:\ProgramData\ssh` and your own `.ssh` folder |
| `programs.txt` | the installed programs, to install them again |
| `ssh-state.json`, `bitlocker.txt` | how the SSH server was set, and whether a drive is encrypted |
| `way-back.txt` | the way back of the last section, to read without the board |
| `manifest.json`, `save-log.txt` | every copied file with its size and SHA-256, and what the run printed |
| `reset-kit.ps1`, `capture.ps1` | the two scripts, for after the reset |

Every copy is checked against its file. A file that cannot be copied is listed, and the run ends with exit code 1.
The command `reset-kit.ps1 check <saved folder>` checks the copies again later.

The saved folder holds the board's SSH server keys and your allowed keys. Keep that drive to yourself.

### Start the reset

The reset is Reset this PC with "Keep my files". Our script starts it, so nobody clicks through the Settings of Windows.
Run this in an administrator PowerShell, in the bundle's `board` folder. The menu starts it with the choice X.

```powershell
powershell -ExecutionPolicy Bypass -File reset-kit.ps1 reset
```

The reset starts only when all of this is right:

- The computer is a BC-250.
- A saved copy of the last 6 hours is on the backup drive, with no file missing.
- Windows' repair screen is on, and drive encryption is off.
- The steps 1 to 3 of the checklist are done. The switch `-Force` passes this line only.

The command then says what goes and what stays, and it asks for a yes. After the yes it does this:

- It puts its own script and `capture.ps1` in the saved folder, and it writes `AFTER-THE-RESET.cmd` beside that folder.
- It takes a capture named `before-reset` into the saved folder.
- It asks Windows for the reset, with Windows' own method `doWipePersistUserData`. Microsoft says that it equals "Keep my files".
- Windows takes that call from its own account only. So the script makes the task `bc250-reset-kit-reset` for that account, starts it once and removes it.

This is what the reset changes:

- Every installed program and game goes, with the drivers they brought. The SSH server goes too.
- The settings of Windows go back to their first state.
- Microsoft says that your own files in `C:\Users` stay.
- The EFI partition stays, with `bc250-sbl.efi`, the keys and the policy.

Windows restarts by itself, more than once. Do not switch the board off.
There is no undo. The saved copy and a new download of the games bring back what is gone.
What the command printed is in `reset-log.txt` in the saved folder.

The reset by this command has not been tried on a board yet.

### The first step after the reset

Sign in. Open the folder `bc250-reset` on the backup drive in Explorer, and double-click `AFTER-THE-RESET.cmd`.
Choose Yes when Windows asks. A window opens and runs this from the saved folder:

```powershell
powershell -ExecutionPolicy Bypass -File reset-kit.ps1 after-reset
```

It does three things, and it writes them to `reset-log.txt` in the saved folder:

1. It puts the SSH server back. The next section says what that changes.
2. It runs `capture.ps1 after-reset -Reset -Hours 48`, which saves the logs that the reset left behind.
3. It prints the checklist, with the next step.

### Put the SSH server back after the reset

The reset removes OpenSSH Server, so no other PC reaches the board.
The step `after-reset` puts it back. To run that part alone, use an administrator PowerShell in the saved folder:

```powershell
powershell -ExecutionPolicy Bypass -File reset-kit.ps1 ssh
```

This is what it changes:

- It installs Windows' optional feature OpenSSH Server when it is missing. Windows downloads it.
- It puts the saved files back in `C:\ProgramData\ssh`. A file that was there goes to `C:\bc250\backup\ssh-<time>` first.
- It gives the private server keys and `administrators_authorized_keys` to the administrators and Windows only.
- It puts back the files of your `.ssh` folder that are missing, and the default shell when one was set.
- It starts the service `sshd`, sets it to start with Windows, and opens port 22 in the firewall.

Nothing else stops working. The undo is `reset-kit.ps1 ssh-off`. It stops the service and sets it to start by hand.
The files and the firewall rule stay. What the two commands print is also in `C:\bc250\logs`.

After `ssh` alone, run `capture.ps1 after-reset -Reset -Hours 48` too. It saves the logs that the reset left behind.

## Check and switch the settings around a reset

Five points decide whether the reset and a start without test signing can work.
`reset-kit.ps1` reads all five, and it switches four of them. Open the list in an administrator PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File reset-kit.ps1 menu
```

The command `reset-kit.ps1 checks` prints the same five points and changes nothing.

| Point | Needed | Switch | What else changes | Undo |
| --- | --- | --- | --- | --- |
| Memory integrity | off | `memory-integrity on` or `off` | With it on, Windows may refuse the GPU driver. | the other word |
| Drive encryption | off | `drive-encryption off`, on only explains itself | Windows decrypts the drive, which can take hours. | in the Settings of Windows |
| Windows' repair screen | on | `repair-screen on` or `off` | With it off, the way back from the repair screen needs a Windows 11 USB stick. | the other word |
| Test signing | on, until our policy is active | `test-signing on` or `off` | With it off, Windows loads the GPU driver only with Secure Boot on and our policy active. | the other word |
| Backup drive | on | none, it is on by itself when a drive is connected | | |

Memory integrity and test signing change at the next restart. The list shows both states until then.

A backup drive is a disk or a stick with a drive letter of its own. Without one the tool is not available.
The list then shows the four settings in gray under the red line "No drive connected, tool not available."
No switch works then, from the list or as a command.

The switch `test-signing off` is refused in two cases: Secure Boot is not on, or the policy `BC-250 driver trust`
is not listed as signed, enforced and authorized. Windows would not load the GPU driver at the next start then.
With `-Force` the command turns test signing off all the same.

Two switches of the list only explain themselves when you choose them.
Drive encryption does not go on. An encrypted drive asks for its recovery key when the Secure Boot answer changes.
The backup drive is the fifth switch, and nobody turns it. It is on when a drive is connected.

Each switch prints what was, what is and its undo. It writes the same to `C:\bc250\logs`.
Make a restore point before a switch.

## The checklist for a start without test signing

!!! warning "Compatibility"
    A start without test signing needs Windows 11, version 24H2 or later, with the April 2026 update or a later one.
    It works on every edition but Home. It needs a 64-bit AMD or Intel system.

    | Windows | Start without test signing | How we know |
    | --- | --- | --- |
    | Windows 11 Pro | works in a virtual machine | We tried it on build 26300. It has not been tried on the BC-250 yet. |
    | Windows 11 Home | does not work | Microsoft leaves the feature out of Home. |
    | Windows 11 Pro for Workstations, Pro Education, Education, Enterprise, Enterprise LTSC, IoT Enterprise and SE | not tried | Microsoft says that every edition but Home works. Its page names none of them. |
    | Windows 10 and older | does not work | The feature is in Windows 11, version 24H2 or later, only. |

    Microsoft's page is [Custom kernel signers](https://learn.microsoft.com/en-us/windows/security/application-security/application-control/app-control-for-business/design/custom-kernel-signers).

    `reset-kit.ps1 checks` and `reset-kit.ps1 steps` read the Windows of the board and say whether it fits.
    On Windows 11 Home or an older Windows, `test-signing off` refuses.

The command `reset-kit.ps1 steps` prints one checklist and changes nothing. The menu shows it with the choice T.

The checklist has two parts. "Before a step" lists what must be right before anything changes on the board.
Five steps follow, each with its proof read off the board.

| Part | What it reads |
| --- | --- |
| Before a step | The version and edition of Windows, the backup drive and a saved copy on it. A restore point of the last 24 hours, Windows' repair screen, drive encryption and memory integrity. The bundle's files against their checksums. |
| Step 1 | this start went through `bc250-sbl.efi`, and the program knows the Secure Boot answer |
| Step 2 | the three key lists on the EFI partition, the answer of this start, and what Windows says about Secure Boot |
| Step 3 | the policy file, `secure.on`, and the policy in Windows' list |
| Step 4 | Windows was installed after the saved copy was made |
| Step 5 | the SSH server, test signing off, the driver loaded by the policy, and the GPU on our driver |

A line shows `[x]` when its proof is there, and `[ ]` when it is not. It shows `[?]` when the board did not say.
The last line names the next step. The three game series of step 6 are not read here.

The line of step 4 has not been tried on a board. It is not known yet whether Reset this PC changes the install date of Windows.

Run `capture.ps1` before and after each step all the same.
The checklist says where the board is, and a capture keeps the record.

## Check that the board still holds

Run `reset-kit.ps1 holds` after every start and after every change. The menu shows it with the choice H.
It changes nothing. It writes its lines to `C:\bc250\logs` and ends with 1 when a line is open or was not read.

The first list says whether the board works as before.

| Line | What it reads | Good when |
| --- | --- | --- |
| bc250-sbl.efi ran | the status line of this start | it says `bc250=1` and `err=0x0` |
| It is the one of this bundle | the file on the EFI partition, and the version in the status line | both match the bundle's file |
| Threads | Windows' count, and the two tables in the status line | 16 threads, with `pm=1` and `stub=1` |
| GPU driver | the device, the service and the loaded driver file | the device is OK, the service runs, and the file is the one of the installed build |
| CUs | the newest count in the driver's own log | 38 |
| GPU clock limit | the driver's power report | 1800 MHz |
| Memory for the GPU | the split in the status line | 8192 MB |
| Picture | the mode Windows shows now | 1920x1080 at 60 Hz |
| Sound | the GPU's audio device, its output in Windows, and the driver's own line | the device is OK, there is an output, and the driver set it up |
| Devices | every device with a problem | only the three that always have one |

The sound line reads that sound is ready. It plays nothing.

`reset-kit.ps1 sound` plays three seconds of silence and then three beeps on Windows' default output. The menu has it as P.
While the tone plays it reads the meter of that output. It changes no setting, and writes its lines to `C:\bc250\logs`.

| Line | Good when |
| --- | --- |
| Windows has an output for sound | there is a default output |
| It is the GPU's output | the output belongs to the GPU's audio device, so the sound goes over the display cable |
| Not muted | the output is not muted, and its volume is above zero |
| The output carried the tone | the meter showed the beeps, and nothing in the silence before them |

The meter shows what Windows sends to the driver. It cannot hear the display.
So after a new driver, run it and listen: three beeps must come out of the display.
On the BC-250 it ran on 24-12-2026, with driver build 0.7.216.122-bc250.1: the meter showed the beeps, and they were heard.

The second list says whether anything is left of an older install.

| Line | What it reads | Good when |
| --- | --- | --- |
| EFI partition | every file in `\EFI\bc250` | each one is a file that `bc250-sbl` writes |
| Boot entries | the file each boot entry of the firmware starts | every file is there, and one entry is ours |
| Driver store | the added drivers for a display | there is one, and it is ours |
| Certificate | our signing certificates that Windows trusts | there is one, the one of this bundle |
| Services | the file of every service and driver | none is gone |
| Installed programs | the folder and the uninstaller of every entry | none is gone |
| Start-up | what starts with Windows, and the tasks outside Microsoft's own | none starts a file that is gone |
| Firewall | the program of every rule | none is gone |
| Restart | file changes and updates that wait | nothing waits |

The expected values are in one table of the script, `$Expect`.
A line shows `[x]`, `[ ]` or `[?]`, as in the checklist. A line that was not read is no pass.

Two kinds of firewall rule are not counted: a rule for a program in Windows' own folder, and a rule for Edge.
Windows and Edge leave such rules behind themselves.

The check finds what points to a file that is gone. It does not know which folders and registry keys a removed program leaves.

A file of an older install on the EFI partition goes with `install.ps1 tidy` of `bc250-sbl`.

## The record of starts

Windows on the BC-250 randomly freezes at a restart: no picture, no network, and only a hard reset helps.
The action `starts` of `reset-kit.ps1` lists every end of Windows on the board and the start after it. That way a pattern can show.

```powershell
powershell -ExecutionPolicy Bypass -File board\reset-kit.ps1 starts
```

It counts the restarts, the power offs and the ends without a close. It names every restart that was not good.
It also splits the restarts by a connected USB disk, and by an action of our own programs before it.

Windows' own log rolls over, and the start log of `bc250-sbl.efi` holds 16 starts.
So the rows are kept in `C:\bc250\logs\starts.csv`. Each run adds the new rows and keeps the old ones.
`holds` adds them too, and ends with one line of counts. The menu shows the list with L.

| Column | What it holds | Read from |
|---|---|---|
| `started` | When that Windows started | The System log, Kernel-General 12 |
| `ended` | When Windows closed. Empty for an end without a close | Kernel-Power 109 |
| `how` | `restart`, `power off`, `no close`, `stopped in sbl` or `stopped after sbl` | Event 1074, and the start log |
| `by` | The program that asked for it | Event 1074 |
| `up_min` | The minutes Windows had been up | The two times above |
| `close_ms` | How long Windows took to close | Diagnostics-Performance 200 |
| `usb_disk` | The USB disks Windows saw in that session | Partition/Diagnostic 1006 |
| `ours` | What our own programs did in that session | The names of their logs in `C:\bc250\logs`, and of the copies of the boot entries in `C:\bc250\backup` |
| `next_start`, `away_s` | The next start, and the seconds until it | Kernel-General 12 |
| `power_lost` | `yes` when the board had lost its power before the next start | The start log: the core unlock ran again. It needs `cores.on` |
| `sbl_start` | The number of the next start in the start log | The start log |
| `verdict` | See the next table | The columns above |

| Verdict | When |
|---|---|
| `good` | A restart that was back within 60 seconds. On the BC-250 a good one takes 13 to 22 seconds |
| `slow` | A restart that was back later, where the start log no longer tells why |
| `frozen` | A restart after which the board had lost its power: somebody had to switch it off |
| `hung` | A start that reached `bc250-sbl.efi` and not Windows |
| empty | A power off, or an end without a close: a hard reset, a power cut or a crash while Windows ran |

Its limits:

- It names what was done before a restart, not the cause of a freeze.
- A freeze from before the record shows as `slow`, because its start is no longer in the start log.
- The logs of `status` and `holds` are not named under `ours`: those actions only read.
- A USB disk counts when Windows saw it. A disk that was connected and not seen is not counted.
- How Windows ended is read from its English text.

## The way back when Windows does not start

This is for a board with the Secure Boot answer of `bc250-sbl.efi` on.
The file `\EFI\bc250\secure.on` on the EFI partition is the switch. Delete it, and at the next start the board is
a board without Secure Boot again. Nothing else has to change. This way back has not been tried on a board yet.

The command `reset-kit.ps1 way-back` prints the steps below. `save` writes them to `way-back.txt` on the other drive.

### From Windows' own repair screen

1. Get to the blue repair screen. It comes by itself after Windows failed to start two or three times.
   Else switch the board on, and hold its power button until it is off when the Windows logo shows.
   Do that three times in a row. A Windows 11 USB stick with "Repair your computer" works too.
2. Choose Troubleshoot, then Advanced options, then Command Prompt.
   If it asks for a BitLocker recovery key, choose "Skip this drive". The EFI partition is not encrypted.
3. Type these lines, each followed by Enter:

    ```text
    mountvol S: /s
    del S:\EFI\bc250\secure.on
    del S:\EFI\bc250\secure.once
    dir S:\EFI\bc250
    ```

    "Could not find" after a `del` is fine. The list must show no `secure.on` and no `secure.once`.
4. If `mountvol` gives an error, give the EFI partition its letter with `diskpart`, then type the lines of step 3:

    ```text
    diskpart
    list volume
    select volume <the number of the volume with Fs FAT32 and Info System>
    assign letter=S
    exit
    ```

5. Type `exit`, and choose Continue.

### From a Linux USB stick

Start the board from the stick and open a terminal. The second line is an example.
Take the `vfat` partition of the board's own drive from the list that the first line prints.

```bash
lsblk -f
sudo mount /dev/nvme0n1p1 /mnt
sudo rm -f /mnt/EFI/bc250/secure.on /mnt/EFI/bc250/secure.once
ls /mnt/EFI/bc250
sudo umount /mnt
```

Take the stick out and restart.

### After it

Windows starts without Secure Boot. With test signing off it does not load the GPU driver then.
The picture comes from Microsoft's basic display driver, at a low resolution. That is expected.
Windows may ask for a BitLocker recovery key at that start. It is in your Microsoft account, at <https://aka.ms/myrecoverykey>.

Then run `install.ps1 status` in the bundle's `sbl` folder, in an administrator PowerShell.
It says what is on the EFI partition now. Change nothing more before that is read.
