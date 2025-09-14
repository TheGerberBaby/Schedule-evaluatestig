@echo off
setlocal

REM Elevates and launches the DEV GUI wizard (PowerShell 5.1)
set "SCRIPT=%~dp0src\EvaluateStigScheduler_dev.ps1"

if not exist "%SCRIPT%" (
  echo [ERROR] Cannot find "%SCRIPT%".
  exit /b 1
)

REM Build a single argument string for powershell.exe
set "PSARGS=-NoProfile -ExecutionPolicy Bypass -STA -File \"%SCRIPT%\" -Gui"

REM Elevate and launch
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList '%PSARGS%'"

exit /b %ERRORLEVEL%
