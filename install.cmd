@rem SPDX-License-Identifier: GPL-3.0-or-later
@rem Double-click this file on the BC-250. It asks for administrator rights and opens the install's menu
@rem (install.ps1 menu), so that no command has to be typed.
@powershell -NoProfile -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-NoExit','-File','\"%~dp0install.ps1\"','menu'"
