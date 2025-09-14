# Evaluate-STIG Scheduler v2.4 (Single-File GUI+CLI)

This version consolidates into a single script `EvalauteStigScheduler.ps1` that supports both GUI and CLI. A minimal `Run-As-Admin.cmd` launcher is provided for convenience. No compiled code; PowerShell 5.1 + WinForms only; offline-only.

## What’s New in v2.4
- Single primary script (`EvalauteStigScheduler.ps1`) with `-Gui` to launch a dark-themed WinForms Wizard.
- Monthly scheduling support:
  - Day-of-month (1–31 and Last Day via Day 31 mapping)
  - Nth weekday (First/Second/Third/Fourth/Last × Mon–Sun) using ScheduledTasks API
- Auto-parameter UI on Welcome: parses the target script’s `param()` using the PowerShell AST (no execution). Generates controls:
  - Switch → CheckBox
  - [ValidateSet] → ComboBox
  - int → NumericUpDown
  - string → TextBox
  - Default values are prefilled when statically available in the AST
- New staging toggle: “Include entire script directory (recursive)”
- Robust quoting and API-first for complex/long commands; schtasks used only for simple Once/Daily/Weekly with short command lines
- Logging: Transcript to `scripts/wizard_logs/wizard-<UTC>.log`

## Quick Start — GUI (Recommended)
- Non-admin:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\EvalauteStigScheduler.ps1 -Gui
```
- Admin launcher (recommended for registering SYSTEM/highest tasks):
```
Run-As-Admin.cmd
```

### Wizard Pages
- Welcome
  - Pick the target `.ps1`
  - Toggle: Include entire script directory (recursive)
  - Auto-generated Arguments panel and live Preview Command
- Configure
  - Task Name, Description
  - Schedule: Once, Daily, Weekly (pick days), Monthly (Day-of-month or Nth weekday)
  - Start Date/Time
  - Run As: Current User or SYSTEM, and Highest Privileges
  - Selected script is read-only with a “Change…” link back to Welcome
- Review
  - Shows the exact command line (`powershell.exe -File "<staged\script.ps1>" ...`)
  - Shows trigger details
  - Buttons: Register Task, Unregister Task, Test Run Now, Save Log

## Quick Start — CLI
```powershell
# Register monthly on the 15th at specified time, run as SYSTEM, include full directory
powershell -NoProfile -ExecutionPolicy Bypass -File .\EvalauteStigScheduler.ps1 -Register `
  -TaskName "MyTask" -Description "Demo" `
  -Script "C:\Path\To\MyScript.ps1" -IncludeDirectory `
  -UserContext SYSTEM -Highest `
  -Schedule Monthly -StartAt "2025-09-15 14:00" -DayOfMonth 15

# Register last Friday monthly
powershell -NoProfile -ExecutionPolicy Bypass -File .\EvalauteStigScheduler.ps1 -Register `
  -TaskName "MyTask" -Script "C:\Path\To\MyScript.ps1" `
  -Schedule Monthly -StartAt "2025-09-26 14:00" -WeeksOfMonth Last -NthWeekday Friday

# Weekly Mon/Wed/Fri
powershell -NoProfile -ExecutionPolicy Bypass -File .\EvalauteStigScheduler.ps1 -Register `
  -TaskName "MyTask" -Script "C:\Path\To\MyScript.ps1" `
  -Schedule Weekly -StartAt "2025-09-12 09:00" -WeeklyDays Monday,Wednesday,Friday

# Unregister
powershell -NoProfile -ExecutionPolicy Bypass -File .\EvalauteStigScheduler.ps1 -Unregister -TaskName "MyTask"

# Test run
powershell -NoProfile -ExecutionPolicy Bypass -File .\EvalauteStigScheduler.ps1 -TestRun -TaskName "MyTask"
```

## Staging Details
- Stage root: `%ProgramData%\EvaluateStigScheduler`.
- Per-task folder: `%ProgramData%\EvaluateStigScheduler\<TaskName>` (non-alphanumeric chars are replaced with `_`).
- If “Include Directory (recursive)” is checked:
  - Copies the script’s parent directory into the stage dir; action points to the staged script filename.
- Otherwise, only the script file is copied.
- Scheduled Task action always points to the staged copy.

## Notes & Limitations
- “Last Day” is implemented by using Day 31 in `-DaysOfMonth`, which Task Scheduler interprets as the last valid day.
- AST default parsing uses literal default expressions; complex expressions are not evaluated.
- No credentials are stored. Offline-only. Writes are confined to the stage root and `scripts/wizard_logs/`.
- For complex or long commands, the ScheduledTasks API is used. `schtasks` is attempted only for simple Once/Daily/Weekly and short commands.
