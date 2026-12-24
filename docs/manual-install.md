<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

![Placeholder for this page's icon](images/placeholder-icon.svg){ .page-icon }

# Install by hand

These steps are for development. A regular install goes through bc250-windows, as [Install](install.md) says.

The install runs on a BC-250 only. `install.ps1` refuses on a computer without the BC-250's GPU, PCI `1002:13FE`.

!!! warning "Make a restore point and a backup first"

    The driver has no boot-loop guard. Make a restore point and a restorable backup of the board before every install.

## Before you start

- Check that the board runs the stock BIOS, P5.00.
- Make a restore point.
- Make a restorable backup of the board.
- Turn on test signing. Without it, Windows loads the driver only with Secure Boot on and the code integrity policy
  `BC-250 driver trust`. That second way is not tested on a board yet.
- Copy the [bundle's zip](build.md#the-bundle) to the board and unpack it.

Run the commands below in PowerShell as an administrator.

### The BIOS

```
Get-CimInstance Win32_BIOS | Select-Object SMBIOSBIOSVersion, ReleaseDate
```

On the stock BIOS, `SMBIOSBIOSVersion` reads `P5.00`.

### A restore point

Windows makes one restore point in 24 hours at most. This value turns that wait off, and the board has it:

```
New-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' -Name SystemRestorePointCreationFrequency -PropertyType DWord -Value 0 -Force
```

Read it back:

```
Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' -Name SystemRestorePointCreationFrequency
```

System Restore must be on for drive C:

```
Enable-ComputerRestore -Drive 'C:\'
```

Make the restore point, then list the restore points:

```
Checkpoint-Computer -Description 'Before the driver install' -RestorePointType MODIFY_SETTINGS
Get-ComputerRestorePoint
```

### A backup

The backup is an image of every partition Windows needs to start. On the board these are the EFI partition, C: and
the recovery partition. The image of the board is about 165 GB.

```
wbadmin start backup -backupTarget:D: -allCritical -quiet
```

`D:` is the backup drive. A later backup to the same drive keeps the earlier ones as versions. List them:

```
wbadmin get versions -backupTarget:D:
```

The list names each version with its time.

On the board, a USB 3 backup drive disturbed the Bluetooth keyboard while it was plugged in.
Plug the drive in for the backup only.

### Test signing

```
bcdedit /set testsigning on
```

Restart the board afterward.

## The steps

Double-click `install.cmd` in the bundle folder. It asks for administrator rights and opens a menu:

| Choice | What it does |
| --- | --- |
| 1 | Status: reads the board and changes nothing, then the checks below |
| L | Chooses the driver to install from the library |
| P | Makes a restore point |
| K | Starts a full backup of the board, in a window of its own. It takes about an hour |
| A | Adds this bundle to the library. Shown only when it is not in it yet |
| 2 | Removes the running driver |
| 3 | Restarts the board |
| 4 | Installs the chosen driver |
| 5 | Restarts the board |
| 6 | Finishes: your own settings back, then the checks |
| 7 | Restarts the board |
| 8 | Other install: without the state steps |
| 9 | Other install: carries over the settings of a removed driver |
| 10 | Repair: installs the driver again from nothing, in 3 parts |
| Q | Closes the window |

### The driver library

The menu keeps every driver version it is given in `C:\ProgramData\bc250-windows-driver-library`, one folder per
version. Remove does not touch it. Choice A copies the bundle into it and checks every file of the copy. The
library also gets the newest `install.ps1` and `install.cmd`: open the menu from there, because the newest script works
with every version. The menu lists each version with its tester name, such as 39v8, checks its files, and marks the
one the GPU runs. A version is Beta until it is approved: an empty file `approved` in its folder says so. Choose the
driver to install with L.

### Restore point and backup

Choices 2, 4, 8, 9 and 10 change the board. They stay locked until a restore point is newer than the last driver
change. A full backup of the board (Bare Metal Recovery) newer than that change is optional: it takes about an hour.
The menu shows both boxes.

The menu ticks the boxes itself, from Windows' restore points and from `wbadmin get versions`. The last driver change
is the last finish, or before the first one, the time Windows installed the driver's service. P makes a restore
point. Its name ends with its date and time, so no two restore points have the same name.
K repeats the last backup to the same drive. The commands `remove`, `install` and `repair` check the same,
also when you type them.

### The checks after finish

Finish puts your own driver settings back, then reads the board: the driver it runs, each of your own settings, the
CPU's cores, the display scale and the screen's EDID. Windows keeps a display scale per EDID. A TV that answers with
128 bytes in one start and 256 in another is two screens to Windows, each with its own scale. Finish saves the driver's
log and settings, Windows' warnings since the start and the install's log in the library's `logs` folder, for the
driver's maker. Your user name and the computer's name are left out.

### The order

Take the choices from top to bottom. Every restart has a line of its own:

1. Choice 1, to read what is on the board.
2. Choice L to choose the driver. Choice P, and K too when you want a full backup.
3. Choice 2, then choice 3 to restart the board.
4. Choice 4, then choice 5. Windows puts the driver on the GPU at that shutdown.
5. Wait about 2 minutes after the start. Then choice 6.
6. Choice 7, to restart once more. Your own settings count from that start.

Choices 8 and 9 take the place of choice 4. A choice that changes the board asks first. The board restarts only when
you choose 3, 5 or 7.

## Repair

Choice 10 installs the driver again from nothing. Use it when the driver is installed but does not work as it should.

The repair has three parts, with a restart between them. Each time you choose 10, it does the next part:

1. Remove. Then restart the board with choice 3.
2. Install. Then restart the board with choice 5, and wait about 2 minutes after the start.
3. Finish.

The menu's top line says which part is next. The repair never restarts the board itself, and it refuses a part when
the board was not restarted since the part before it. When you run choice 2, 4 or 6 during a repair, the repair ends
and choice 10 starts at part 1 again.

Each choice is a command too, in PowerShell as an administrator in the bundle folder:

1. Read what is on the board. This changes nothing, and writes only the script's log.

    ```
    powershell -ExecutionPolicy Bypass -File install.ps1 status
    ```

2. Remove an earlier bc250kmd driver, upstream's or ours. Then restart the board.

    ```
    powershell -ExecutionPolicy Bypass -File install.ps1 remove
    ```

3. Install. Then restart the board. Windows puts the driver on the GPU at that shutdown.

    ```
    powershell -ExecutionPolicy Bypass -File install.ps1 install
    ```

4. Wait about 2 minutes after the start. Then finish the settings.

    ```
    powershell -ExecutionPolicy Bypass -File install.ps1 finish
    ```

## What install checks first

`install` checks the board before any change. It stops with every reason it finds, and then nothing was changed.
It stops when:

- a file of the bundle is missing or differs from `bundle.json`
- test signing is off, and the second way is closed: Secure Boot is off, or the code integrity policy
  `BC-250 driver trust` is not listed as signed, enforced and authorized
- another bc250kmd package is in the driver store
- the GPU runs a bc250kmd package already
- the service key of an earlier driver exists
- the state folder holds a `pending.bin` of an install that did not finish
- the state folder holds a removal record, and you gave no switch for it

Run `remove` and restart the board to clear the first reasons of an earlier driver.

## The two switches

- `-NoStateSteps` leaves out the two steps of upstream's state worker. The driver then makes its own settings store.
- `-CarryOver` takes over the settings of a removed driver, when the state folder holds its removal record.

Without a removal record the install starts from clean settings and needs no switch.

## What install changes

- It runs LunarG's Vulkan Runtime installer from the bundle's `redist` folder, when `vulkan-1.dll` is missing or
  older in `System32` or `SysWOW64`. It first checks LunarG's signature. A newer loader stays as it is.
- It copies the four tools to `C:\Program Files\amdgpu-wddm\tools`, with upstream's license files beside them.
- It trusts our certificate in the computer's Root and TrustedPublisher stores.
- It sets `TdrDelay` to 10 and writes down the value it replaced.
- It writes the router's policy keys under `HKLM\SOFTWARE\amdgpu-wddm`.
- It runs the state worker's `prepare` step, unless you gave `-NoStateSteps`.
- It stages the driver package. Windows installs it on the GPU at the next shutdown.

## What finish changes

`finish` first checks that the GPU runs our package and that the loaded driver file is ours. Then:

- It runs the state worker's `ack` step, unless you gave `-NoStateSteps`.
- It sets the GPU's audio function to message interrupts.
- It puts the driver's ADL folders on the computer's PATH.
- It registers the H.264 encoder.
- It runs `bc250kmd_cli fan auto store`.
- It turns off the record of recent launches for your user.

`fan auto store` gives the fan back to the board's own curve, the BIOS's Fan Setting.
The driver's own curve has a load boost: after a fast rise in temperature it runs the fan at full speed for about a
minute, also at 40 °C. The driver still reads the fan and the temperatures, but no longer sets the fan.
`bc250kmd_cli fan curve standard store` puts the driver's curve back.

It also reports the Vulkan loader.
The driver needs the Vulkan loader, `vulkan-1.dll`. Windows has none of its own.
Four of the driver's libraries load it: Direct3D 11 in 64 and 32 bits, the desktop path and OpenGL.
`install` brings it, and winget offers it too, as `KhronosGroup.VulkanRT`.
The loader has no uninstaller. Our record names the folders that had no loader before the install, and `remove`
deletes the loader's files there again. A loader that was there before stays.

## The log and the record

The script writes both in `C:\ProgramData\bc250-windows-driver`:

- `install.log` holds every line the script showed.
- `record.json` holds what the install changed, so the remove can put it back.

## CU unlock

`cu-unlock.ps1` switches on the GPU's extra compute units (CUs), with the masks this board passed its test with.
It is for development, and it is not tested on the board yet. Never use the masks of another board.

It needs:

- a driver built with `patches/0003-cu-unlock.patch`. The script refuses to set the masks on another driver.
- the board's results file from BC-250 CU Unlock, `bc250-cu-unlock-results-<board>.json`
- [a restore point](#a-restore-point) and [a backup](#a-backup)

The script is in the bundle's `board` folder, and in `tools\board` in the repository. Run it on the board, in
PowerShell as an administrator:

1. Read the setting, and what the driver did at its last start. This changes nothing.

    ```
    powershell -ExecutionPolicy Bypass -File cu-unlock.ps1 status
    ```

2. Switch the CUs on for the next start only, then restart the board. The start after it has 24 CUs again.

    ```
    powershell -ExecutionPolicy Bypass -File cu-unlock.ps1 once -Results <results file>
    ```

3. Switch them on at every start, from the next restart. Do this only after step 2 worked.

    ```
    powershell -ExecutionPolicy Bypass -File cu-unlock.ps1 install -Results <results file>
    ```

4. Go back to 24 CUs, from the next restart.

    ```
    powershell -ExecutionPolicy Bypass -File cu-unlock.ps1 uninstall
    ```

The script writes only the driver's setting, `CuUnlockMasks` and `CuUnlockOnce`, under
`HKLM\SYSTEM\CurrentControlSet\Services\bc250kmd\Parameters`. The driver writes the masks to the GPU at the end of
its start and reads them back. When they differ, it puts the 24 CUs back for that start.
