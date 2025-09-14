param(
  [string]$VersionFile = (Join-Path $PSScriptRoot '..\VERSION')
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$src  = Join-Path $repo 'src'
$dist = Join-Path $repo 'dist'

# Read version
$Version = (Get-Content -LiteralPath $VersionFile -Raw).Trim()
if (-not $Version) { throw 'VERSION file is empty.' }

# Clean dist
if (Test-Path $dist) { Remove-Item $dist -Recurse -Force }
New-Item -ItemType Directory -Path $dist | Out-Null

# Copy source (expand wildcard)
Copy-Item -Recurse -Force -Path (Join-Path $src '*') -Destination $dist

# Syntax check
Get-ChildItem $dist -Filter *.ps1 -Recurse | ForEach-Object {
  $ast=$null;$tokens=$null;$errors=$null
  $null=[System.Management.Automation.Language.Parser]::ParseFile($_.FullName,[ref]$tokens,[ref]$errors)
  if ($errors -and $errors.Count -gt 0) {
    throw "Parse error in $($_.FullName): " + ($errors | ForEach-Object { $_.Message } -join '; ')
  }
}

# Build manifest
@{
  version = $Version
  builtOn = (Get-Date).ToString('s')
} | ConvertTo-Json | Out-File (Join-Path $dist 'build.json') -Encoding UTF8

Write-Host "Build complete for version $Version"
