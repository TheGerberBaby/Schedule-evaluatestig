# Evaluate-STIG Scheduler (Repo Overview)

This repository hosts the Evaluate-STIG Scheduler scripts and packaging.

- Pure PowerShell 5.1 + WinForms (no compiled code).
- Offline-friendly: build and pack with PowerShell only.
- v2.4 promoted to `src/` as the source of truth.

## Layout
- `src/` — Active source (v2.4 script).
- `build/` — `build.ps1` (copies and validates), `pack.ps1` (zip + SHA256SUMS).
- `dist/` — Build output (gitignored).
- `versions/` — Historical versions (read-only archives).
- `.github/workflows/release.yml` — CI: tag → build → zip → GitHub Release.
- `VERSION` — Current semantic version.
- `CHANGELOG.md` — Release notes.

## Local Build
```powershell
# From repo root
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\build.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\pack.ps1
```
Artifacts:
- `dist/` contains the distributable files.
- `EvaluateStigScheduler_v<version>.zip` in repo root.
- `SHA256SUMS.txt` with hashes for integrity verification.

## Release via GitHub
- Bump the version in `VERSION`.
- Commit and tag: `git tag v<version>` then `git push --tags`.
- GitHub Actions creates a Release and attaches the zip + checksums.

## Notes
- Keep `versions/` immutable. New releases are GitHub Releases.
- Follow semantic versioning: MAJOR.MINOR.PATCH.
