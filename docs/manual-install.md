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
- Turn on test signing. Windows does not load the driver without it.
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
| 1 | Status: reads the board and changes nothing |
| 2 | Removes an earlier driver |
| 3 | Restarts the board |
| 4 | Installs |
| 5 | Restarts the board |
| 6 | Finishes |
| 7 | Other install: without the state steps |
| 8 | Other install: carries over the settings of a removed driver |
| 9 | Repair: installs the driver again from nothing, in 3 parts |
| Q | Closes the window |

Above the choices, the menu says whether the GPU runs this bundle's driver. Choice 4 stops without a change when
it does.

A choice that changes the board asks first. The board restarts only when you choose 3 or 5.

Take the choices 1 to 6 from top to bottom:

1. Choice 1, to read what is on the board.
2. Choice 2, then choice 3 to restart the board.
3. Choice 4, then choice 5. Windows puts the driver on the GPU at that shutdown.
4. Wait about 2 minutes after the start. Then choice 6.

Choices 7 and 8 take the place of choice 4.

## Repair

Choice 9 installs the driver again from nothing. Use it when the driver is installed but does not work as it should.

The repair has three parts, with a restart between them. Each time you choose 9, it does the next part:

1. Remove. Then restart the board with choice 3.
2. Install. Then restart the board with choice 5, and wait about 2 minutes after the start.
3. Finish.

The menu's top line says which part is next. The repair never restarts the board itself, and it refuses a part when
the board was not restarted since the part before it. When you run choice 2, 4 or 6 during a repair, the repair ends
and choice 9 starts at part 1 again.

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
- test signing is off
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
