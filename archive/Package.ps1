$ErrorActionPreference = 'Stop'

$fileNames = @('EvalauteStigScheduler.ps1','EvalauteStigScheduler.Wizard.ps1','README.md')
$out = 'SHA256SUMS.txt'

# Resolve files and verify existence
$fileItems = @()
foreach ($name in $fileNames) {
    $item = Get-Item -LiteralPath $name -ErrorAction Stop
    $fileItems += $item
}

# Generate hashes for source files
$lines = foreach ($fi in $fileItems) {
    $h = Get-FileHash -Algorithm SHA256 -Path $fi.FullName
    '{0}  {1}' -f $h.Hash, $fi.Name
}
Set-Content -Path $out -Encoding ascii -Value $lines

# Create zip from FileInfo objects plus SHA256SUMS.txt
$zip = 'EvaluateStigScheduler_v2.1.zip'
if (Test-Path $zip) { Remove-Item $zip -Force }
$toZip = $fileItems + (Get-Item -LiteralPath $out)
Compress-Archive -Path $toZip -DestinationPath $zip

# Hash for zip and append to list
$zipHash = (Get-FileHash -Algorithm SHA256 -Path $zip).Hash
Add-Content -Path $out -Encoding ascii -Value ("{0}  {1}" -f $zipHash, (Split-Path -Leaf $zip))

Write-Host "Created $zip and SHA256SUMS.txt"
