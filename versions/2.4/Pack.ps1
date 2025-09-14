$ErrorActionPreference = 'Stop'
$verDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$root   = Split-Path -Parent $verDir

# Ensure finalized script is present (skip if same path)
$src = Join-Path $root '2.4/EvalauteStigScheduler.ps1'
$dst = Join-Path $verDir 'EvalauteStigScheduler.ps1'
if ((Resolve-Path $src).Path -ne (Resolve-Path $dst).Path) {
    Copy-Item -Force -LiteralPath $src -Destination $dst
}

# Create ZIP
$zipPath = Join-Path $verDir 'EvaluateStigScheduler_v2.4.zip'
if (Test-Path $zipPath) { Remove-Item -Force $zipPath }
Compress-Archive -Path (Join-Path $verDir '*') -DestinationPath $zipPath -Force

# SHA256 for zip
$zipHash = (Get-FileHash -Algorithm SHA256 -Path $zipPath).Hash
$line    = '{0}  {1}' -f $zipHash, (Split-Path -Leaf $zipPath)
Set-Content -Path (Join-Path $verDir 'SHA256SUMS.txt') -Value $line -Encoding ASCII

Write-Host ('Created: ' + $zipPath)
Write-Host ('SHA256:  ' + $zipHash)
