@echo off
rem Opens the MHI AC Control window for one air conditioner, without the main tool.
rem Set AC_IP to the IP address of the AC unit (its WF-RAC Wi-Fi adapter, HTTPS 51443).
rem An IP given as the first argument wins: run-mhi-aircon-control.bat 192.168.1.50
rem Copy this file once per AC unit if you want one launcher each (keep it in this folder).

set "AC_IP=192.168.1.50"
set "AC_NAME=MHI air conditioner"

if not "%~1"=="" set "AC_IP=%~1"
set "MHI_MODULE=%~dp0..\mhi-aircon-control.ps1"
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -Command "Add-Type -AssemblyName System.Windows.Forms, System.Drawing; [System.Windows.Forms.Application]::EnableVisualStyles(); try { . $env:MHI_MODULE; Show-MhiAirconControl -Address $env:AC_IP -Name $env:AC_NAME } catch { [void][System.Windows.Forms.MessageBox]::Show('MHI AC Control could not open for ' + $env:AC_IP + [Environment]::NewLine + $_.Exception.Message, 'MHI AC Control', 'OK', 'Warning') }"
