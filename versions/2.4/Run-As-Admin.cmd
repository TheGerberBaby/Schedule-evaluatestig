@echo off
rem Minimal launcher for v2.4 Wizard (STA)
powershell -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0EvalauteStigScheduler.ps1" -Gui
