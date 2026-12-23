@echo off
setlocal
set "KIT=%~dp0files\Uninstall.ps1"
if not exist "%KIT%" (
  echo.
  echo  Right-click the zip, choose Extract All, then run this from the extracted folder.
  echo.
  pause
  exit /b 1
)
rem 32-bit programs (some zip tools) must be sent to the 64-bit PowerShell
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if defined PROCESSOR_ARCHITEW6432 set "PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
"%PS%" -NoProfile -Command "$q=[char]34; Start-Process ($PSHOME + '\powershell.exe') -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File ' + $q + $env:KIT + $q)"
if errorlevel 1 pause
