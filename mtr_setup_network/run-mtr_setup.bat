@echo off
setlocal EnableExtensions
title MTR Windows standardisation (network)

:: ---------------------------------------------------------------------------
::  Run this straight off the share on an MTR NUC, by name or by IP:
::      \\<ShareHost>\<ToolShare>\run-mtr_setup.bat
::      \\<server IP>\<ToolShare>\run-mtr_setup.bat
::
::  Whatever address it is started from is passed to the script (-ShareHost),
::  so everything else is read from that same address. Use the IP on sites
::  where the MTR cannot resolve the server's name.
::
::  It stages the .ps1, its settings file and the config folder to C:\Scripts
::  first, then elevates and runs the LOCAL copy. That order matters: an elevated token is a
::  different logon session and does not inherit the share credentials of the
::  desktop session, so anything read from the share must be copied down
::  BEFORE the UAC prompt.
::
::  Ignore the "CMD does not support UNC paths as current directories"
::  warning - the script uses absolute paths and works regardless.
::
::  Options, in any order (see the readme):
::    -site NAME                 force a site template (a file in config\clients,
::                               e.g. Generic). Not normally needed:
::                               Generic is the default and a template with a
::                               Network pattern is chosen by itself. Also
::                               picked in the setup prompt.
::    -noprompt                  skip the prompts and use the defaults (Q-SYS
::                               Control, Splashtop Streamer, and what the
::                               client and vendor templates in the config
::                               folder leave unticked, are left out).
::    -debug                     extra [diag] console lines in the .ps1 (e.g.
::                               the MSI ProductCode lookup).
::    -sharehost ADDRESS         override the address taken from the launch path.
:: ---------------------------------------------------------------------------

set "PS1=mtr-windows-settings.ps1"
set "CFG=network-settings.psd1"
set "STAGE=C:\Scripts"
set "SELF=%~nx0"
set "SRC=%~dp0"
set "ME=%~f0"
set "ELEVATED="
set "DEBUGARG="
set "NOPROMPTARG="
set "SITEARG="
set "HOSTARG="

:parse
if "%~1"=="" goto :parsed
if /i "%~1"=="/elevated"  set "ELEVATED=1"
if /i "%~1"=="-debug"     set "DEBUGARG=-debug"
if /i "%~1"=="-noprompt"  set "NOPROMPTARG=-noprompt"
if /i "%~1"=="-site"      set "SITEARG=%~2"
if /i "%~1"=="-sharehost" set "HOSTARG=%~2"
shift
goto :parse
:parsed

:: A wrong site name would stop the script before it did anything, and the
:: log-off below would still run - so check it here.
:: A site template is a file in config\clients. Its name has only letters,
:: digits, - and _: anything left after those are taken out is not allowed.
set "SITEBAD="
if defined SITEARG for /f "delims=abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-" %%C in ("%SITEARG%") do set "SITEBAD=1"
if defined SITEBAD (
    echo ERROR: -site "%SITEARG%" is not a template name. Use only letters, digits, - and _.
    echo.
    pause
    exit /b 1
)
if defined SITEARG if not exist "%SRC%config\clients\%SITEARG%.psd1" (
    echo ERROR: -site "%SITEARG%" has no template. The templates are:
    dir /b "%SRC%config\clients\*.psd1"
    echo.
    pause
    exit /b 1
)

:: Started from a UNC path: the server part of it is the share address.
if not defined HOSTARG if "%SRC:~0,2%"=="\\" for /f "tokens=1 delims=\" %%H in ("%SRC%") do set "HOSTARG=%%H"

set "FWD=%DEBUGARG% %NOPROMPTARG%"
if defined SITEARG set "FWD=%FWD% -site %SITEARG%"
if defined HOSTARG set "FWD=%FWD% -sharehost %HOSTARG%"

if defined ELEVATED goto :run


:: --- stage from the share to local disk -------------------------------------
echo.
echo Source : %SRC%
echo Staging: %STAGE%
if defined HOSTARG echo Share  : \\%HOSTARG%
if defined SITEARG echo Site   : %SITEARG%
echo.

if not exist "%SRC%%PS1%" (
    echo ERROR: %PS1% not found next to this batch file.
    echo Check you are connected to the share and run it from there.
    echo.
    pause
    exit /b 1
)
if not exist "%SRC%%CFG%" (
    echo ERROR: %CFG% not found next to this batch file.
    echo Copy network-settings.example.psd1 to %CFG% and fill in the share details.
    echo.
    pause
    exit /b 1
)
:: Started from the staged copy itself (C:\Scripts): nothing to copy.
if /i "%SRC%"=="%STAGE%\" goto :elevate

if not exist "%STAGE%" mkdir "%STAGE%"

copy /y "%SRC%%PS1%" "%STAGE%\%PS1%" >nul
if errorlevel 1 (
    echo ERROR: could not copy %PS1% to %STAGE%.
    echo.
    pause
    exit /b 1
)
copy /y "%ME%" "%STAGE%\%SELF%" >nul
copy /y "%SRC%%CFG%" "%STAGE%\%CFG%" >nul
if errorlevel 1 (
    echo ERROR: could not copy %CFG% to %STAGE%.
    echo.
    pause
    exit /b 1
)

:: The client and vendor templates go with the script. The staged folder is
:: replaced, so a template deleted on the share does not stay on the MTR.
if not exist "%SRC%config\clients\Generic.psd1" (
    echo ERROR: config\clients\Generic.psd1 not found next to this batch file.
    echo.
    pause
    exit /b 1
)
if exist "%STAGE%\config" rmdir /s /q "%STAGE%\config"
xcopy "%SRC%config" "%STAGE%\config\" /e /i /q /y >nul
if errorlevel 1 (
    echo ERROR: could not copy the config folder to %STAGE%.
    echo.
    pause
    exit /b 1
)


:: --- elevate, then re-launch the local copy ---------------------------------
:elevate
net session >nul 2>&1
if %errorlevel% equ 0 (
    call "%STAGE%\%SELF%" /elevated %FWD%
    exit /b
)

echo Requesting administrator rights...
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath ($env:STAGE + '\' + $env:SELF) -ArgumentList ('/elevated ' + $env:FWD) -WorkingDirectory $env:STAGE -Verb RunAs"
exit /b


:: --- elevated pass ----------------------------------------------------------
:run
cd /d "%STAGE%"
set "PSFLAGS="
if defined DEBUGARG set "PSFLAGS=%PSFLAGS% -Debug"
if defined NOPROMPTARG set "PSFLAGS=%PSFLAGS% -NoPrompt"
if defined SITEARG set "PSFLAGS=%PSFLAGS% -Site %SITEARG%"
if defined HOSTARG set "PSFLAGS=%PSFLAGS% -ShareHost %HOSTARG%"
if defined DEBUGARG echo [DEBUG MODE ENABLED]
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%STAGE%\%PS1%"%PSFLAGS%
set "PSEXIT=%errorlevel%"

:: Cancel in the setup prompt, a CONFIG ERROR, or missing share details (fill in
:: %CFG%) exits 2 before anything is changed - no log-off, no restart.
if "%PSEXIT%"=="2" (
    echo.
    echo Stopped before any change: Cancel, a CONFIG ERROR, or missing share details - see above.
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
