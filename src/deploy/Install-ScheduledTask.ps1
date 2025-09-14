#requires -Version 5.1
[CmdletBinding(SupportsShouldProcess=$true)]
param(
  [Parameter(Mandatory)][string]$TaskName,
  [string]$Description = 'Evaluate-STIG scheduled run',
  [ValidateSet('Once','Daily','Weekly')][string]$Schedule = 'Daily',
  [datetime]$StartAt = (Get-Date).Date.AddHours(2),
  [string[]]$WeeklyDays = @('Monday'),
  [switch]$Highest,
  [ValidateSet('SYSTEM','CurrentUser')][string]$RunAs = 'SYSTEM',
  [Parameter(Mandatory)][string]$ActionPath,
  [string]$ActionArgs,
  [string]$ExportXmlPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-Ps64Path {
  try {
    $sysNative = Join-Path $env:WINDIR 'SysNative\\WindowsPowerShell\\v1.0\\powershell.exe'
    if (Test-Path -LiteralPath $sysNative) { return $sysNative }
  } catch {}
  try {
    $sys = Join-Path $env:WINDIR 'System32\\WindowsPowerShell\\v1.0\\powershell.exe'
    if (Test-Path -LiteralPath $sys) { return $sys }
  } catch {}
  return (Get-Command -Name powershell.exe -ErrorAction SilentlyContinue).Source
}

Write-Host ('[INFO] Installing/Updating task: ' + $TaskName)
$psExe = Get-Ps64Path
$act = New-ScheduledTaskAction -Execute $psExe -Argument (('-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $ActionPath) + (if($ActionArgs){' ' + $ActionArgs}else{''}))

switch ($Schedule) {
  'Once'   { $trig = New-ScheduledTaskTrigger -Once -At $StartAt }
  'Daily'  { $trig = New-ScheduledTaskTrigger -Daily -At $StartAt }
  'Weekly' { if (-not $WeeklyDays -or $WeeklyDays.Count -eq 0) { throw 'Weekly schedule requires -WeeklyDays' }; $trig = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $WeeklyDays -At $StartAt }
}

if ($RunAs -eq 'SYSTEM') {
  $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount
} else {
  $principal = New-ScheduledTaskPrincipal -UserId ("{0}\\{1}" -f $env:USERDOMAIN, $env:USERNAME) -LogonType Interactive
}
if ($Highest) { $principal.RunLevel = 'Highest' }

$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit 'PT0H'

if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
  Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
}
Register-ScheduledTask -TaskName $TaskName -Action $act -Trigger $trig -Principal $principal -Settings $settings -Description $Description -Force | Out-Null
Write-Host '[OK] Task installed.' -ForegroundColor Green

if ($ExportXmlPath) {
  try {
    $xml = (Export-ScheduledTask -TaskName $TaskName)
    $dir = Split-Path -Parent $ExportXmlPath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $xml.Save($ExportXmlPath)
    Write-Host ('[OK] Exported XML: ' + $ExportXmlPath) -ForegroundColor Green
  } catch { Write-Warning ('[WARN] XML export failed: ' + $_.Exception.Message) }
}

