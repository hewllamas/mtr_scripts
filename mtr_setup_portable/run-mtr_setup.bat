@echo off
setlocal EnableExtensions
title MTR Windows standardisation

:: ---------------------------------------------------------------------------
::  Run this from the USB stick on an MTR NUC - double-click it.
::
::  Everything it needs is in this folder: mtr-windows-settings.ps1 plus the
::  wallpaper and installers under .\assets. Nothing is read from the network,
::  so there is no staging to C:\Scripts - a USB drive is a local volume and
::  stays visible after the UAC prompt, where a mapped network drive would not.
::
::  The per-host report is written to .\logs on the stick.
::
::  Optional: add -debug (run-mtr_setup.bat -debug) to turn on extra [diag]
::  console lines in the .ps1 (e.g. the MSI ProductCode lookup). Off by
::  default - these are noisy and only meant for chasing a specific bug.
::
::  Optional: add -noprompt to skip the prompts and install the default
::  selection (what the client and vendor templates in .\config leave
::  unticked is left out - see the readme).
::
::  Optional: add -site NAME to force a client template (a file in
::  .\config\clients). Not normally needed: Generic is the default, and it is
::  also picked in the setup prompt.
:: ---------------------------------------------------------------------------

set "PS1=mtr-windows-settings.ps1"
set "HERE=%~dp0"
set "SELF=%~f0"
set "ELEVATED="
set "DEBUGARG="
set "NOPROMPTARG="
set "SITEARG="

:parse
if "%~1"=="" goto :parsed
if /i "%~1"=="/elevated" set "ELEVATED=1"
if /i "%~1"=="-debug"    set "DEBUGARG=-debug"
if /i "%~1"=="-noprompt" set "NOPROMPTARG=-noprompt"
if /i "%~1"=="-site"     set "SITEARG=%~2"
shift
goto :parse
:parsed

:: A wrong site name would stop the script before it did anything, and the
:: log-off below would still run - so check it here.
:: A client template is a file in config\clients. Its name has only letters,
:: digits, - and _: anything left after those are taken out is not allowed.
set "SITEBAD="
if defined SITEARG for /f "delims=abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-" %%C in ("%SITEARG%") do set "SITEBAD=1"
if defined SITEBAD (
    echo ERROR: -site "%SITEARG%" is not a template name. Use only letters, digits, - and _.
    echo.
    pause
    exit /b 1
)
if defined SITEARG if not exist "%HERE%config\clients\%SITEARG%.psd1" (
    echo ERROR: -site "%SITEARG%" has no template. The templates are:
    dir /b "%HERE%config\clients\*.psd1"
    echo.
    pause
    exit /b 1
)

set "FWD=%DEBUGARG% %NOPROMPTARG%"
if defined SITEARG set "FWD=%FWD% -site %SITEARG%"

if defined ELEVATED goto :run

if not exist "%HERE%%PS1%" (
    echo ERROR: %PS1% not found next to this batch file.
    echo Run it from the mtr_setup_portable folder, not on its own.
    echo.
    pause
    exit /b 1
)
if not exist "%HERE%config\clients\Generic.psd1" (
    echo ERROR: config\clients\Generic.psd1 not found next to this batch file.
    echo Copy the whole mtr_setup_portable folder, config folder included.
    echo.
    pause
    exit /b 1
)


:: --- elevate, then re-launch this same file ---------------------------------
net session >nul 2>&1
if %errorlevel% equ 0 (
    call "%SELF%" /elevated %FWD%
    exit /b
)

echo Requesting administrator rights...
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath $env:SELF -ArgumentList ('/elevated ' + $env:FWD) -WorkingDirectory $env:HERE -Verb RunAs"
exit /b


:: --- elevated pass ----------------------------------------------------------
:run
cd /d "%HERE%"
set "PSFLAGS="
if defined DEBUGARG set "PSFLAGS=%PSFLAGS% -Debug"
if defined NOPROMPTARG set "PSFLAGS=%PSFLAGS% -NoPrompt"
if defined SITEARG set "PSFLAGS=%PSFLAGS% -Site %SITEARG%"
if defined DEBUGARG echo [DEBUG MODE ENABLED]
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%HERE%%PS1%"%PSFLAGS%
set "PSEXIT=%errorlevel%"

:: Cancel in the setup prompt, or a CONFIG ERROR, exits 2 before anything is
:: changed - no log-off, no restart.
if "%PSEXIT%"=="2" (
    echo.
    echo Stopped before any change: Cancel, or a CONFIG ERROR shown above.
    pause
    exit /b
)
:: Any other code but 0 and 3010 means the script stopped part way (an error
:: PowerShell could not carry on from). Stay on screen so it can be read.
if not "%PSEXIT%"=="0" if not "%PSEXIT%"=="3010" (
    echo.
    echo The script stopped with exit code %PSEXIT%. No log-off. Read the output above.
    pause
    exit /b %PSEXIT%
)
echo.
echo ---------------------------------------------------------------------
echo Finished on %COMPUTERNAME% as %USERNAME%.
echo Explorer has been restarted - check Start and Taskbar look right.
echo Report saved to "%HERE%logs"
echo.

:: The script exits 3010 (Windows' "restart required") when a restart is
:: pending - e.g. a hostname change - so restart rather than log off.
if "%PSEXIT%"=="3010" (
    echo A restart is pending - restarting in 120 seconds instead of logging off...
    timeout /t 120
    shutdown /r /f /t 0
) else (
    echo Logging off in 120 seconds...
    timeout /t 120
    shutdown /l /f
)
exit /b
