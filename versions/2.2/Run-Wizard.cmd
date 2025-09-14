@echo off
setlocal
set "HERE=%~dp0"
pushd "%HERE%"

REM Double-clickable launcher for the Evaluate-STIG Scheduler Wizard (non-admin)
REM Ensures STA and keeps window open on errors
powershell -NoProfile -STA -ExecutionPolicy Bypass -NoExit -File .\EvalauteStigScheduler.Wizard.ps1

popd
endlocal
