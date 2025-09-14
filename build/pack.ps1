param(
  [string]$VersionFile = (Join-Path $PSScriptRoot '..\VERSION')
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $repo 'dist'
$Version = (Get-Content -LiteralPath $VersionFile -Raw).Trim()
if (-not (Test-Path $dist)) { throw "dist/ not found. Run build.ps1 first." }

# Create a minimal packaging folder from dist containing only release artifacts
$pkg = Join-Path $dist '_package'
if (Test-Path $pkg) { Remove-Item $pkg -Recurse -Force }
New-Item -ItemType Directory -Path $pkg | Out-Null

# Always include the stable script
$stableScript = Join-Path $dist 'EvalauteStigScheduler.ps1'
if (-not (Test-Path $stableScript)) { throw "Stable script not found in dist: $stableScript" }
Copy-Item -LiteralPath $stableScript -Destination $pkg -Force

# Include admin launcher if present
$adminCmd = Join-Path $dist 'Run-As-Admin.cmd'
if (Test-Path $adminCmd) { Copy-Item -LiteralPath $adminCmd -Destination $pkg -Force }

# Optional: include minimal README if present at repo root
$rootReadme = Join-Path $repo 'README.md'
if (Test-Path $rootReadme) { Copy-Item -LiteralPath $rootReadme -Destination (Join-Path $pkg 'README.md') -Force }

$zipName = "EvaluateStigScheduler_v$Version.zip"
$zipPath = Join-Path $repo $zipName
if (Test-Path $zipPath) { Remove-Item $zipPath -Force }

Compress-Archive -Path (Join-Path $pkg '*') -DestinationPath $zipPath -Force

# SHA256 files in package + zip
$sumPath = Join-Path $repo 'SHA256SUMS.txt'
$lines = @()
Get-ChildItem $pkg -Recurse -File | ForEach-Object {
  $h = Get-FileHash -Algorithm SHA256 -Path $_.FullName
  # make path relative to repo root
  $rel = $_.FullName.Substring($repo.Length+1)
  $lines += ('{0}  {1}' -f $h.Hash, $rel)
}
$zipHash = (Get-FileHash -Algorithm SHA256 -Path $zipPath).Hash
$lines += ('{0}  {1}' -f $zipHash, (Split-Path -Leaf $zipPath))
Set-Content -Path $sumPath -Value $lines -Encoding ASCII

Write-Host "Created $zipName"
Write-Host "SHA256SUMS.txt ready"
