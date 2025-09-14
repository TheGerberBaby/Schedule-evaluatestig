@echo off
setlocal
set "HERE=%~dp0"

REM Double-clickable launcher for the Evaluate-STIG Scheduler Wizard (runs as Administrator)
REM Opens an elevated PowerShell window that stays open (-NoExit) and uses STA for WinForms.
powershell -NoProfile -Command "Start-Process -FilePath 'PowerShell.exe' -Verb RunAs -WorkingDirectory '%HERE%' -ArgumentList '-NoProfile -STA -ExecutionPolicy Bypass -NoExit -File ""%HERE%EvalauteStigScheduler.Wizard.ps1""'"

endlocal
