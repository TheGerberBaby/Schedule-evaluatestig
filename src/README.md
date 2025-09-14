# src/ — Active Code

This directory contains the active source of the Evaluate‑STIG Scheduler.

- EvalauteStigScheduler.ps1 — Stable single-file script (GUI + CLI). This is the file promoted to releases.
- EvaluateStigScheduler_dev.ps1 — Development script used for iterative changes and SelfTest validation.
- deploy/ — Optional helpers for scheduled task installation or packaging.
- scripts/ — SelfTest harness, staging helpers, and developer tooling.
- Run-As-Admin.cmd — Convenience launcher for elevating the GUI.

Notes
- Make changes in the dev script during iteration, then promote to the stable script after passing validation.
- Keep `scripts/wizard_logs/` for local logs only; do not commit logs.
- Do not add temporary tools here; use a gitignored `scratch/` at the repo root for experiments.

