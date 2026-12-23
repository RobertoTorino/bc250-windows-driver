<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

![Placeholder for this page's icon](images/placeholder-icon.svg){ .page-icon }

# Game tests

This page says what to record in a game test or a benchmark. It follows the advice of D-Ogi, the driver's developer.

Use the normal build for a benchmark. Never turn on `AMDGPU_WDDM_DDI_TRACE` in a benchmark. It logs every call to the
driver. That costs much CPU time and makes the results wrong.

The commands on this page only read. Run them in an administrator PowerShell on the board, in the folder of the
driver's tools:

```powershell
cd 'C:\Program Files\amdgpu-wddm\tools'
```

## Before the run

```powershell
.\bc250kmd_cli.exe info
.\bc250kmd_cli.exe dpm
.\bc250kmd_cli.exe log summary
```

Each line of the log starts with a number. Write down the last number. After the run you then read only the new lines.

For a log of the game itself, press **Record** in Win GPU Driver before you start the game. Without Record the driver
writes no game log.

## During the run

```powershell
.\bc250kmd_cli.exe dpm trace 300 250 > $env:USERPROFILE\Desktop\dpm-trace.csv
.\bc250kmd_cli.exe budget game.exe
```

| Command | What it does |
| --- | --- |
| `dpm trace 300 250` | Writes a line every 250 ms, for 300 seconds. It has the GPU's clock, load, temperature, power and limits |
| `budget game.exe` | Shows how much video memory the game may use, and how much it uses. It is optional |

The trace is light. It shows when the clock drops, and when the temperature is the reason.

## After the run

```powershell
.\bc250kmd_cli.exe log summary <number>
.\bc250kmd_cli.exe dpm
```

- `<number>` is the number you wrote down before the run.
- `dpm` shows how often the clock went up and down, and how often the temperature held it back.
- After a hang or a crash, also save `log <number>`.
- The game's own log is in `%ProgramData%\amdgpu-wddm\logs\games`.

Read the files before you share them. A log can hold the paths of your games, and a path can hold the name of your Windows account.

## A test to find a problem

Do this in a run of its own, and never use its frame rates as a result.

| What you look for | What to record | Which build |
| --- | --- | --- |
| Memory traffic | `bc250kmd_cli journal` | normal or lab |
| A hang | `bc250kmd_cli waves saved`, after the hang | normal or lab |
| What slows the drawing down | `BC250_DRAW_STATS=1`, `BC250_DEFERRED_SUMMARY_S=30` and `BC250_DEFERRED_LOG=<path>\radv-stats.log` | upstream's own lab build |
| A game that does not start | `AMDGPU_WDDM_DDI_TRACE=1` and `AMDGPU_WDDM_LOG=<path>` | upstream's own lab build |

The last two rows need lab versions of the user-mode files. [Our lab version](build.md#the-lab-version) does not have
them. Its user-mode files are the normal ones, and they do not know these settings.
