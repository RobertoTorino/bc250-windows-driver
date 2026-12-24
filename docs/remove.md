<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

![Placeholder for this page's icon](images/placeholder-icon.svg){ .page-icon }

# Remove

This page is for development, as [Install by hand](manual-install.md) is.

`remove` takes away every bc250kmd driver, upstream's or ours, and everything the driver left on the board.
It never runs upstream's uninstaller, and it reads no removal record of upstream's.

```
powershell -ExecutionPolicy Bypass -File install.ps1 remove
```

Restart the board afterward. The GPU then runs on Microsoft Basic Display Adapter.

## What it takes away

Four sources leave files and keys on the board. They are our install, the driver package, the driver while it runs,
and upstream's installer on a board that had it. `remove` takes away what all four leave:

- every bc250kmd package in the driver store
- the service `bc250kmd`, with its settings
- the scheduled tasks named `amdgpu-wddm`, upstream's RunOnce entry, and the task of `restart-log.ps1`
- the H.264 encoder's registration
- the values and keys the driver package left in the display adapter's keys
- Vulkan registrations of the driver under `HKLM\SOFTWARE\Khronos`
- `HKLM\SOFTWARE\amdgpu-wddm`, after it saves a copy of the key in the bundle folder
- the driver's entries on the computer's PATH
- shortcuts that point into `C:\Program Files\amdgpu-wddm`
- the folder `C:\Program Files\amdgpu-wddm`
- our certificate and upstream's, from the Root and TrustedPublisher stores
- `HKCU\Software\amdgpu-wddm` of every account
- in every account's `%LOCALAPPDATA%`: `amdgpu-wddm`, the Mesa shader caches `mesa_shader_cache`,
  `mesa_shader_cache_db` and `mesa_shader_cache_sf`, and the folders of the board test scripts
- the driver's logs in every account's `%TEMP%` and in `C:\Windows\Temp`
- the driver's state and board memory in `C:\Windows\System32\drivers\DriverData\amdgpu-wddm`
- the driver's own logs in `C:\Windows\ServiceState\bc250kmd`
- the desktop driver's debug logs in `C:\BC250\e26\umdlogs`
- upstream's copy of the board's memory setting, in the registry key `amdgpu-wddm-board-memory`
- `C:\ProgramData\amdgpu-wddm`, upstream's installer data and the game logs
- the Vulkan loader, when our install put it on the board
- `C:\ProgramData\bc250-windows-driver`, our install's log and record

Only SYSTEM may change the driver's state folder and the profiles of the system accounts.
So `remove` deletes the files in a one-time scheduled task that runs as SYSTEM, and removes the task at once.

A file in use by a program cannot go at once. The task marks it for deletion at the next restart, with all that
is left in its folder. Windows deletes them at the restart, before any program starts. The log names such a file as
"in use, goes at the restart". Choose Restart and not Shut down. With fast startup on, a shutdown is not a full
restart, and the files stay.

It stops when Windows refuses to delete a driver package.

## What it puts back

`remove` puts `TdrDelay` and the audio function's interrupt setting back only when our record names the change.
A setting that upstream's installer made stays as it is.

## The check at the end

`remove` ends with a check of every place in the list above, and names each thing that is left.
The check runs before our data folder goes, because the record in it names the Vulkan loader of our install.

A file that goes at the restart needs no second `remove`.

Our data folder stays when something else is left, because the next `remove` needs the record. Then restart the
board and run `remove` again. It takes away what is left and then the data folder.

`status` runs the same check, under "Everything of the driver on the board".

## What stays

These are not the driver's, and `remove` leaves them as they are:

- your own driver settings, such as the CU unlock, the GPU's highest clock and the fan's setting. `remove` writes them
  in `C:\ProgramData\bc250-windows-driver-settings\settings.json`, and the next install's `finish` puts them back.
  They count from the restart after `finish`. To start from the factory values, delete that folder before the install.
- test signing, Secure Boot and the code integrity policies
- a Vulkan loader that was on the board before our install

## The log

`remove` writes its log into the bundle folder, as `remove-<time>.log`, so that nothing of it stays on the board.
The copy of `HKLM\SOFTWARE\amdgpu-wddm` goes there too, as `removed-<time>-software.reg`.

## The proof

`footprint.ps1` in the bundle's `board` folder takes a picture of the board before an install and after the remove,
and lists every difference. See [Board tests](board-tests.md#prove-that-remove-leaves-nothing).
