# Evaluate-STIG Scheduler Wizard (PS 5.1)

This package contains a PowerShell 5.1 WinForms wizard and an integrated single-file scheduler for running `Evaluate-STIG.ps1` on a schedule (Once/Daily/Weekly). No compiled code, no external dependencies.

## Files
- `EvalauteStigScheduler.ps1` — Integrated script with optional built-in GUI. Right-click Run (STA relaunch included) or run with `-Gui`.
- `EvalauteStigScheduler.Wizard.ps1` — Domain-specific WinForms wizard with:
  - Welcome page (instructions)
  - Configure page (Task Name/Description, Script Path, Once/Daily/Weekly + weekly days, Start Time, Run As Current User or SYSTEM, Highest Privileges, CLI Args)
  - Live output pane, Register/Unregister buttons, Preview Command, Save Log
- `README.md` — This file
- `SHA256SUMS.txt` — Hashes of the above files

## Requirements
- Windows PowerShell 5.1
- STA (single-threaded apartment) for WinForms (the scripts auto-handle STA when you use `-Gui` or right-click run)

## Quick Start — Wizard
```powershell
# From the package directory
powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\EvalauteStigScheduler.Wizard.ps1
```
1. On Welcome: point to your `Evaluate-STIG.ps1` and paste CLI args if needed.
2. Click Next >
3. On Configure: select Once/Daily/Weekly (choose days for Weekly), Start Time, Run As, and privileges.
4. Click Register Task. Use Preview Command to inspect the exact command line.

## Quick Start — Integrated Script GUI
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\EvalauteStigScheduler.ps1 -Gui
```

## Development & Testing

### SelfTest Harness (Dev Script Only)
The development script includes a comprehensive SelfTest harness for validation:

```powershell
# Run SelfTest directly
powershell -NoProfile -ExecutionPolicy Bypass -File .\src\EvaluateStigScheduler_dev.ps1 -SelfTest

# Use automation-friendly test runner
.\src\scripts\Run-SelfTest.ps1

# Quiet mode for CI/CD
.\src\scripts\Run-SelfTest.ps1 -Quiet

# View latest test report
.\src\scripts\View-TestReport.ps1 -ShowDetails

# Build validation pipeline
.\build\validate.ps1
```

**SelfTest Coverage:**
- T0: PowerShell AST parsing validation
- T1: Parameter discovery with synthetic scripts  
- T2: Single-file staging validation
- T3: Recursive directory staging with `.esstageignore`
- T4: Staging mode detection (ZIP vs fallback)
- T5: Command line quoting with complex paths
- T6: Scheduler API dry run (requires admin)

**GUI Integration:** Press `F9` or click "SelfTest" button in Review tab.

## Unregister Task
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\EvalauteStigScheduler.ps1 -Unregister
```

## Notes
- The scripts automatically fallback from `schtasks` to the PowerShell scheduled task API if the command line exceeds the 261 char limit.
- For SYSTEM (no popups), select Run As SYSTEM in the wizard.
- Weekly scheduling supports selecting specific days; the wizard passes `/SC WEEKLY /D MON,TUE,...` to `schtasks` and uses `New-ScheduledTaskTrigger -Weekly -DaysOfWeek` for the PowerShell method.

## Support
If you need tweaks (branding, tooltips, keyboard tab order, or a Back button), these can be added easily without changing the scheduler logic.
