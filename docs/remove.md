<!-- SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0 -->

# Remove

`remove` takes away every bc250kmd driver, upstream's or ours. It never runs upstream's uninstaller, and it reads
no removal record of upstream's.

```
powershell -ExecutionPolicy Bypass -File install.ps1 remove
```

Restart the board afterward. The GPU then runs on Microsoft Basic Display Adapter.

## What it takes away

- every bc250kmd package in the driver store
- the service `bc250kmd`
- the scheduled tasks named `amdgpu-wddm`, and upstream's RunOnce entry
- the H.264 encoder's registration
- the values the driver left in the display adapter's keys
- `HKLM\SOFTWARE\amdgpu-wddm`, after it saves a copy of the key
- the driver's entries on the computer's PATH
- shortcuts that point into `C:\Program Files\amdgpu-wddm`
- the folder `C:\Program Files\amdgpu-wddm`
- our certificate and upstream's, from the Root and TrustedPublisher stores

It stops when Windows refuses to delete a driver package.

## What it puts back

`remove` puts `TdrDelay` and the audio function's interrupt setting back only when our record names the change.
A setting that upstream's installer made stays as it is.

## What stays

- test signing
- the state files in `C:\Windows\System32\drivers\DriverData\amdgpu-wddm\StateV2`
- `C:\ProgramData\amdgpu-wddm`, upstream's installer data
- the per-user data in `HKCU\Software\amdgpu-wddm` and `%LOCALAPPDATA%\amdgpu-wddm`
- the Vulkan loader and the Visual C++ runtime

A removal record among the state files stops the next install until you choose a [switch](install.md#the-two-switches).
