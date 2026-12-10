@echo off
setlocal
REM MTR / AV PC diagnostic - REPORT + LIVE MONITOR of camera / USB drops
REM Leave the window open. Drops show in RED, reconnects in GREEN.
REM Stop with Ctrl+C (not the X): the zip, including monitor_log.csv, is written when it stops.
REM Result: one zip in the logs folder next to this file: mtr_diag_<PC>_<date-time>.zip
REM Asks for administrator rights for full detail. Choose No and it runs without, with less.

if "%~1"=="-elevated" goto run
fltmc >nul 2>&1
if not errorlevel 1 goto run
echo Asking for administrator rights. Choose No to run without (less detail).
set "MTRDIAG_SELF=%~f0"
powershell.exe -NoProfile -Command "try { Start-Process -FilePath $env:MTRDIAG_SELF -ArgumentList '-elevated' -Verb RunAs -ErrorAction Stop; exit 0 } catch { exit 1 }"
if not errorlevel 1 exit /b 0
echo Not elevated - running without administrator rights.
echo.

:run
if defined MTRDIAG_RAN goto again
set "MTRDIAG_RAN=1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0mtr_diag.ps1" -Days 60 -Monitor -IntervalSec 5 -OutDir "%~dp0logs"
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="2" goto fail
if "%RC%"=="3" goto fail
if "%RC%"=="4" goto fail
echo Monitor stopped. Results are in the logs folder next to this file.
goto end
:fail
echo FAILED - exit code %RC%. See the message above.
:end
pause
exit /b %RC%

:again
echo The launcher reached its start a second time in this window - not running again.
pause
exit /b 0
