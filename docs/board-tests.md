<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

![Placeholder for this page's icon](images/placeholder-icon.svg){ .page-icon }

# Board tests

A test that freezes the board or stops a start leaves little behind by itself.
Five scripts keep a record, bring the picture back, or prove what `remove` leaves. None of them is part of the
install.

| Script | Where it is | Where it runs |
| --- | --- | --- |
| `freeze-watch.ps1` | `tools\board` in the repository | another PC, over the network |
| `restart-log.ps1` | the bundle's `board` folder | the board, in an administrator PowerShell |
| `refresh-test.ps1` | the bundle's `board` folder | the board, over SSH from another PC |
| `footprint.ps1` | the bundle's `board` folder | the board, in an administrator PowerShell |
| `capture.ps1` | the bundle's `board` folder | the board, in an administrator PowerShell |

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
