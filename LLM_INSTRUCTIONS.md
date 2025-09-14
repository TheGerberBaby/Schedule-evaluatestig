# LLM CONTRIBUTION INSTRUCTIONS

These rules guide automated changes to this repository so the codebase stays clean, consistent, and production-ready.

## 1) Project constraints (must follow)
- Windows only: pure PowerShell 5.1 + WinForms UI.
- No compiled code, no Python, no external dependencies.
- Offline-first operation; scripts must work without internet.
- Prefer native APIs (ScheduledTasks, Event Log API) and built-ins.

## 2) Repository layout and purpose
- `src/` — Single source of truth for active code (stable: single-file GUI+CLI `EvalauteStigScheduler.ps1`).
- `build/` — PowerShell build and pack scripts.
- `dist/` — Build artifacts (gitignored).
- `versions/` — Historical releases (immutable snapshots; do not modify existing snapshots).
- `archive/` — Old/loose scripts kept for reference; do not use for active work.
- `.github/workflows/` — CI pipelines (build + release on tag).
- Root: `VERSION`, `CHANGELOG.md`, `.gitignore`, `README.md`.

Note: The stable filename is intentionally `EvalauteStigScheduler.ps1`. Do not rename it.

## 3) Golden rules for making changes
- Read first, then write: inspect existing files before adding anything new. Do not duplicate functionality.
- Keep it tidy: if you create a helper, reuse it. If you add a temporary/testing tool, remove it when done.
- Don't scatter files at the repo root. Put active code only in `src/`.
- Never write to existing snapshots in `versions/`. New snapshots are created on promotion to stable.
- Keep PRs small and cohesive. Commit messages should describe the intent and the impact.

## 4) Adding new features
- Implement in `src/EvalauteStigScheduler.ps1` unless a new file is absolutely necessary.
- If you must add files, place them under `src/` and document them in `src/README.md`.
- Follow existing patterns for UI controls, parameter discovery, logging, and scheduling.
- Validate syntax via `build/build.ps1`. Ensure there are no parser errors.

## 5) Temporary/testing tools
- Use a `scratch/` directory (gitignored) for experiments. Clean it up before finishing.
- Do not commit test scaffolding, mock data, or one-off scripts.
- If logging or extra artifacts are produced, ensure they land in `dist/` or another gitignored location.

## 6) Versioning and releases
- Bump the semantic version in `VERSION` when you are intentionally changing behavior or UX.
- Update `CHANGELOG.md` with a short, clear entry of changes.
- Tag release as `vX.Y.Z`. CI will:
  - Run `build/build.ps1` and `build/pack.ps1`.
  - Produce `EvaluateStigScheduler_v<version>.zip` and `SHA256SUMS.txt`.
  - Publish a GitHub Release with those artifacts.
- On promotion to stable, snapshot to `versions/<X.Y>/` (immutable). Do not modify existing snapshots.

## 7) Coding style and UX
- Maintain PS 5.1 compatibility. WinForms only; no WPF.
- Keep UI consistent with existing styling, fonts, and colors.
- Prefer small helpers (e.g., `Write-Info`, `Write-Ok`, `Write-ExceptionDetail`) over ad-hoc inline code.
- Avoid breaking changes. If unavoidable, document clearly in `CHANGELOG.md`.

## 8) Security and privacy
- Do not store secrets. Use secure prompts (`Get-Credential`) or switches for privileged actions.
- Avoid writing outside expected locations (`%ProgramData%` for staging, local `logs/` or `scripts/wizard_logs/`).
- Respect offline usage; do not add network calls.

## 9) Checklist before commit
- Code compiles (AST parse has no errors) via `build/build.ps1`.
- No duplicated functions; reused or refactored as needed.
- No temporary/scratch files committed.
- Updated `VERSION` and `CHANGELOG.md` if behavior changed.
- Repo remains clean: only `src/` changed for code.

## 10) Testing before delivering (required)
- Always validate locally after any change that affects behavior or UX.
- Minimum steps to test:
  - Run `build/build.ps1` to catch parser errors.
  - Launch GUI when UI code changed:
    - `powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\src\EvalauteStigScheduler.ps1 -Gui`
  - If a launcher is added/changed, test it explicitly:
    - Admin: `src\Run-As-Admin.cmd` should elevate and open the GUI.
  - If packaging changed, run `build/pack.ps1` and confirm the zip contains expected files.
  - Fix any errors you encounter before proceeding. Do not leave broken launchers or scripts.
- If you had to create temporary test scaffolding, remove it before finalizing the change.

## 11) Examples of good actions
- Add a new UI control by extending existing helpers and wiring it into the same event model.
- Implement presets or settings using the established pattern and store them in a consistent location.
- Improve logs by reusing the shared helpers (e.g., `Write-Ok`) rather than adding a new writer.

## 12) Examples of actions to avoid
- Creating a second copy of a script with a slightly different name in the root or `versions/`.
- Leaving test tools or sample scripts in the repository.
- Modifying `versions/` contents or adding new historical folders by hand.

Follow these to keep the codebase clean, predictable, and release-ready.

## 13) Stable vs Dev Workflow
- Stable (frozen): `versions/<X.Y>/EvalauteStigScheduler.ps1` is the immutable snapshot for that release. Do NOT edit files under `versions/`.
- Dev (active): All new development MUST occur under `src/` without touching the `versions/` folder.
- Dev file naming: Use `src/EvaluateStigScheduler_dev.ps1` (or another explicit `*_dev.ps1` name) while iterating. Keep the stable `src/EvalauteStigScheduler.ps1` unchanged until promotion.
- Promotion to stable:
  - Verify the dev script passes the test checklist below.
  - Copy/replace to `src/EvalauteStigScheduler.ps1` ONLY when ready.
  - Bump `VERSION` (e.g., 2.7.0), update `CHANGELOG.md`, then snapshot to `versions/<X.Y>/`.
- Never develop directly in `versions/` or change historical snapshots.

## 14) Auto-backup before edits (to prevent regressions)
- Before changing any main script in `src/`, create an auto-backup (timestamped) to a gitignored path:
  - `dist/backups/<yyyyMMdd_HHmmss>_EvalauteStigScheduler.ps1`
- Command:
  - PowerShell:
    - `New-Item -ItemType Directory -Path 'dist/backups' -Force | Out-Null; Copy-Item -LiteralPath 'src/EvalauteStigScheduler.ps1' -Destination ("dist/backups/{0}_EvalauteStigScheduler.ps1" -f (Get-Date -Format 'yyyyMMdd_HHmmss')) -Force`
- If working in a dev script (e.g., `*_dev.ps1`), still keep timestamped backups under `dist/backups/` before large refactors.
- Do not commit backups. `dist/` remains gitignored.

## 15) Git workflow (optional but strongly recommended)
- Initialize Git and commit current state:
  - `git init`
  - `git add .`
  - `git commit -m "chore: import stable snapshot and setup dev script"`
- Branching:
  - Create a dev branch for ongoing work: `git checkout -b dev`
  - Commit small, cohesive changes often with descriptive messages.
- Protect stability:
  - Keep `main` as the stable branch.
  - Merge `dev` into `main` only after completing the test checklist and bumping `VERSION` + `CHANGELOG.md`.
- Tag releases:
  - After promoting to stable, tag with `vX.Y.Z`: `git tag vX.Y.Z && git push --tags`
  - CI (if configured) will build and publish release artifacts.

## 16) Stable promotion checklist (must pass)
- Build/parse success: `build/build.ps1` runs without errors.
- GUI launch sanity: `powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\src\EvalauteStigScheduler.ps1 -Gui`
- Core flows: Register/Unregister/Test triggers for Once/Daily/Weekly/Monthly.
- CLI builder: Arguments correctly passed from both GUI-generated list and CLI `-ArgsList`.
- Presets & Export: Save/Load preset works; Export .cmd produces a runnable command.
- Run as: SYSTEM and CurrentUser work; Highest privileges applied when requested.
- Staging: IncludeDirectory copies contents correctly; action points to staged script.
- SelfTest: Development script passes all validation tests (run `.\src\scripts\Run-SelfTest.ps1`).
- Offline-ready: No network assumptions added.

## 17) SelfTest Harness (Development Validation)

The dev script includes a comprehensive SelfTest harness for validation:

```powershell
# Run SelfTest directly
powershell -NoProfile -ExecutionPolicy Bypass -File .\src\EvaluateStigScheduler_dev.ps1 -SelfTest

# Use test runner for automation
.\src\scripts\Run-SelfTest.ps1 -Quiet

# View test reports
.\src\scripts\View-TestReport.ps1 -ShowDetails

# Build validation pipeline
.\build\validate.ps1
```

Test Coverage: AST parsing, parameter discovery, file staging, command quoting, scheduler API dry run.
GUI Integration: F9 key or SelfTest button in Review tab.
CI/CD Ready: JSON reports, proper exit codes, quiet mode support.

## 18) Style Guide (Authoring Standard)

Use this concise, enforceable standard to keep contributions consistent across time and tools.

- Structure
  - Active code lives only in `src/`. Stable: `src/EvalauteStigScheduler.ps1`; Dev: `src/EvaluateStigScheduler_dev.ps1`.
  - Keep the dev script organized with regions in this order: Header & AI Contract, Globals/Constants, Helpers, Scheduler Ops, UI Construction, Event Wiring, CLI Entry Points, SelfTest Wiring.
  - Before large edits, back up to `dist/backups/<yyyyMMdd_HHmmss>_<name>.ps1`.

- Naming
  - Functions: PascalCase with approved verbs (Get/Set/New/Test/Invoke/Start/Stop/Write), e.g., `Invoke-StartSchedulerRun`.
  - Parameters & variables: camelCase, e.g., `-taskName`, `$logPath`.
  - UI controls: `$btnRun`, `$txtOutput`, `$chkRunAsSystem`, `$cmbFrequency`, `$dtpStartTime`.
  - Keep stable filename exactly `EvalauteStigScheduler.ps1`; use `*_dev.ps1` for active iteration.

- Function pattern
  - Use `CmdletBinding()` and `[Parameter()]` attributes.
  - Validate inputs (`ValidateNotNullOrEmpty`, `ValidateSet`, etc.).
  - Handle errors with `try/catch`, `Write-Error -ErrorRecord $_`, rethrow if caller must react.
  - Return structured objects; avoid `Write-Host` for data.

- Logging, quoting, and security
  - Log via existing helpers (e.g., `Write-Info`, `Write-Ok`, `Write-ExceptionDetail`) — do not introduce ad-hoc writers.
  - Build CLI with established quoting helpers; do not hand-roll quoting.
  - Use `Get-Credential` or secure strings when prompting for secrets; never log secrets.

- UI (WinForms) rules
  - Create controls consistent with existing fonts/colors.
  - Event handlers should be small and call helpers; enable/disable controls in `try/finally`.
  - Avoid blocking the UI thread; if long-running, use async patterns and `BeginInvoke` for UI updates.

- Formatting
  - 4-space indentation; no tabs.
  - Prefer lines <= 120 chars; break pipelines for readability.
  - Minimize globals; if needed for UI, use `$global:` sparingly and consistently.

- Testing before commit
  - `./build/build.ps1` parses without errors.
  - `./src/scripts/Run-SelfTest.ps1 -Quiet` (or `-SelfTest` on the dev script) passes.
  - Launch GUI for UI changes: `powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\src\EvalauteStigScheduler.ps1 -Gui`.

- Canonical templates (for reuse)

Function template

```powershell
function Invoke-SafeAction {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string] $taskName
    )
    begin {}
    process {
        try {
            if ($PSCmdlet.ShouldProcess($taskName, "Invoke action")) {
                [pscustomobject]@{ TaskName = $taskName; Status = 'Success' }
            }
        }
        catch {
            Write-Error -ErrorRecord $_
            throw
        }
    }
    end {}
}
```

UI click handler pattern

```powershell
$btnRun.Add_Click({
    try {
        $btnRun.Enabled = $false
        $params = Get-CurrentGuiParams
        Invoke-StartSchedulerRun @params
        Write-Ok "Run started."
    }
    catch {
        Write-Error -ErrorRecord $_
        Write-ExceptionDetail -ErrorObject $_
    }
    finally {
        $btnRun.Enabled = $true
    }
})
```

### Coding workflow preferences

- Focus on the areas of code relevant to the task.
- Do not touch code that is unrelated to the task.
- Write thorough tests for all major functionality (use the SelfTest harness and `./build/validate.ps1`).
- Avoid making major changes to the patterns and architecture of how a feature works after it has shown to work well, unless explicitly instructed.
- Always think about what other methods and areas of code might be affected by code changes.

### High-priority: Coding pattern preferences

- Always prefer simple solutions.
- Avoid duplication of code whenever possible; search for existing helpers/patterns before adding new ones.
- Write code that accounts for different contexts (dev script vs stable script; GUI vs CLI).
- Only make changes that are requested or clearly related to the request and well understood.
- When fixing a bug, try existing patterns/technology first; avoid introducing new patterns unless necessary. If a new pattern is adopted, remove the old implementation to prevent duplicate logic.
- Keep the codebase very clean and organized (respect file layout/regions; keep active code in `src/`).
- Avoid committing one-off scripts; if a temporary tool is needed, place it under a gitignored `scratch/` and remove before finalizing.
- Keep individual functions under ~200–300 lines; refactor if they grow beyond that. (The main script is single-file by design; use helpers to keep units small.)
- Mocking data is only for tests; never mock or stub data in code paths that run in dev/stable modes.
- Do not overwrite user environment or configuration unexpectedly; write artifacts only to sanctioned paths and never modify user `.env`-style files.

