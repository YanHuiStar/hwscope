@echo off
chcp 65001 >nul
rem remote_collect.bat - HwScope remote collect launcher (Windows)
rem Usage: remote_collect.bat -H root@10.0.0.1 [--modules gpu,cpu] [--OutDir D:\hwout] [--InstallItems 1,2]
rem Help : remote_collect.bat -h   (or no argument) -> prints the full usage from the ps1
rem Note : for interactive SSH password, prefer running remote_collect.ps1 directly in PowerShell
cd /d "%~dp0"
rem -h cannot be bound by PowerShell itself: parameter names are case-insensitive and -H exists,
rem so the launcher intercepts -h / --help / -? / (no args) and calls the ps1 with -Help.
if "%~1"=="" goto noargs
rem IMPORTANT: -h must be compared CASE-SENSITIVELY. A case-insensitive match would
rem   also catch "-H" (the SSH target flag) and print help instead of collecting.
if "%~1"=="-h" goto showhelp
if /i "%~1"=="--help" goto showhelp
if /i "%~1"=="-help" goto showhelp
if /i "%~1"=="-?" goto showhelp
powershell -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0remote_collect.ps1" %*
exit /b %errorlevel%

:noargs
powershell -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0remote_collect.ps1" -Help
exit /b 1

:showhelp
powershell -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0remote_collect.ps1" -Help
exit /b 0
