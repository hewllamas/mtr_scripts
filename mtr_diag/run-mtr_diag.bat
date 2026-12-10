@echo off
setlocal
REM MTR / AV PC diagnostic - REPORT ONLY (read-only, changes nothing)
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
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0mtr_diag.ps1" -Days 60 -OutDir "%~dp0logs"
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" goto ok
echo FAILED - exit code %RC%. See the message above.
goto end
:ok
echo Done. Results are in the logs folder next to this file.
:end
pause
exit /b %RC%

:again
echo The launcher reached its start a second time in this window - not running again.
pause
exit /b 0
