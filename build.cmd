@rem SPDX-License-Identifier: GPL-3.0-or-later
@rem Double-click this file: it opens the build's menu (build.ps1 -Menu), so that no command has to be typed.
@pwsh -NoProfile -File "%~dp0build.ps1" -Menu
@if errorlevel 1 pause
