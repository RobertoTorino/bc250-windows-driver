@rem SPDX-License-Identifier: GPL-3.0-or-later
@rem Double-click this file: it opens Windows Driver Dashboard, a window with a tile for each tool (tools\dashboard).
@rem The first time, it makes the venv .venv-windows with requirements-dev.txt. That needs the network once.
@echo off
setlocal
set "PYTHON=%~dp0.venv-windows\Scripts\python.exe"
"%PYTHON%" -c "import PyQt6, pytest, mkdocs" 2>nul && goto start
echo the venv: installing requirements-dev.txt in .venv-windows (once)
if not exist "%PYTHON%" py -m venv "%~dp0.venv-windows" || goto failed
"%PYTHON%" -m pip install -q -r "%~dp0requirements-dev.txt" || goto failed
:start
cd /d "%~dp0tools"
"%PYTHON%" -m dashboard
if errorlevel 1 pause
exit /b
:failed
echo making the venv failed
pause
exit /b 1
