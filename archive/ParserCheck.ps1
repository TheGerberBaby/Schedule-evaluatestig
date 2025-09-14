param(
  [Parameter(Mandatory)] [string]$Path
)
$ErrorActionPreference = 'Stop'
$tokens = New-Object 'System.Collections.ObjectModel.Collection[System.Management.Automation.Language.Token]'
$errors = New-Object 'System.Collections.ObjectModel.Collection[System.Management.Automation.Language.ParseError]'
[void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $Path).Path, [ref]$tokens, [ref]$errors)
if ($errors -and $errors.Count -gt 0) {
  'ERRCOUNT=' + $errors.Count
  $errors | ForEach-Object {
    'Line: ' + $_.Extent.StartLineNumber + ', Col: ' + $_.Extent.StartColumnNumber
    'Message: ' + $_.Message
    'Extent:  ' + ($_.Extent.Text -replace "`r?`n"," ")
    '---'
  }
  exit 2
} else {
  'ERRCOUNT=0'
}
