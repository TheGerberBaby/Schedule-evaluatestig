$ErrorActionPreference = 'Stop'

$fileNames = @(
  'EvalauteStigScheduler.ps1',
  'EvalauteStigScheduler.Wizard.ps1',
  'README.md',
  'Run-Wizard.cmd',
  'Run-Wizard-Admin.cmd',
  'MinimalScheduler.ps1'
)
$out = 'SHA256SUMS.txt'

# Resolve files
$fileItems = foreach ($name in $fileNames) { Get-Item -LiteralPath $name -ErrorAction Stop }

# Hash the files
$lines = foreach ($fi in $fileItems) {
  $h = Get-FileHash -Algorithm SHA256 -Path $fi.FullName
  '{0}  {1}' -f $h.Hash, $fi.Name
}
Set-Content -Path $out -Encoding ascii -Value $lines

# Package as v2.3 zip
$zip = 'EvaluateStigScheduler_v2.3.zip'
if (Test-Path $zip) { Remove-Item $zip -Force }
$toZip = $fileItems + (Get-Item -LiteralPath $out)
Compress-Archive -Path $toZip -DestinationPath $zip

# Hash the zip and append to list
$zipHash = (Get-FileHash -Algorithm SHA256 -Path $zip).Hash
Add-Content -Path $out -Encoding ascii -Value ("{0}  {1}" -f $zipHash, (Split-Path -Leaf $zip))

Write-Host "Created $zip and refreshed SHA256SUMS.txt"


