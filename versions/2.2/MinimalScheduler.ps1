#requires -Version 5.1
<#
MinimalScheduler.ps1
A lean PowerShell-only task scheduler wrapper. No GUI, no temp editing. Parameters map 1:1 to the created Scheduled Task.

Examples:
  # Register for current user, Once, next minute
  powershell -NoProfile -ExecutionPolicy Bypass -File .\MinimalScheduler.ps1 -TaskName 'HostInfo Test' -TaskDescription 'Test' -TriggerType Once -StartTime (Get-Date).AddMinutes(1) -ScriptPath 'C:\Path\Dummy-Evaluate.ps1' -CliArguments '-OutputPath "C:\Users\Public\Documents"'

  # Weekly under SYSTEM (run elevated)
  powershell -NoProfile -ExecutionPolicy Bypass -File .\MinimalScheduler.ps1 -TaskName 'Weekly HostInfo' -TriggerType Weekly -WeeklyDays Monday,Wednesday,Friday -StartTime '2025-09-10 02:00:00' -RunAsSystem -ScriptPath 'C:\Path\Dummy-Evaluate.ps1'

  # Unregister
  powershell -NoProfile -ExecutionPolicy Bypass -File .\MinimalScheduler.ps1 -TaskName 'HostInfo Test' -Unregister
#>

[CmdletBinding()]
param(
  [Parameter(Mandatory=$true)]
  [string]$TaskName,

  [Parameter(Mandatory=$false)]
  [string]$TaskDescription = '',

  [Parameter(Mandatory=$true)]
  [ValidateSet('Once','Daily','Weekly')]
  [string]$TriggerType,

  [Parameter(Mandatory=$true)]
  [datetime]$StartTime,

  [Parameter(Mandatory=$false)]
  [int]$RandomDelayMin = 0,

  [Parameter(Mandatory=$false)]
  [string[]]$WeeklyDays = @(),

  [Parameter(Mandatory=$false)]
  [switch]$RunAsSystem,

  [Parameter(Mandatory=$false)]
  [switch]$RunWithHighest,

  [Parameter(Mandatory=$false)]
  [string]$RunAsUser = "$env:USERDOMAIN\$env:USERNAME",

  [Parameter(Mandatory=$true)]
  [string]$ScriptPath,

  [Parameter(Mandatory=$false)]
  [string]$CliArguments = '',

  [Parameter(Mandatory=$false)]
  [switch]$Unregister
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($Unregister) {
  $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  if ($existing) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "OK Unregistered task '$TaskName'" -ForegroundColor Green
  } else {
    Write-Host "Task '$TaskName' not found." -ForegroundColor Yellow
  }
  return
}

# Validate script exists
if (-not (Test-Path -LiteralPath $ScriptPath)) {
  throw "CLI script not found: $ScriptPath"
}

# Build trigger
switch ($TriggerType) {
  'Daily' {
    $t = $StartTime
    if ($t -lt (Get-Date)) { $t = (Get-Date -Hour $StartTime.Hour -Minute $StartTime.Minute -Second 0).AddDays(1) }
    $trigger = New-ScheduledTaskTrigger -Daily -At $t
  }
  'Weekly' {
    $t = $StartTime
    if ($t -lt (Get-Date)) { $t = (Get-Date -Hour $StartTime.Hour -Minute $StartTime.Minute -Second 0).AddDays(1) }
    if (-not $WeeklyDays -or $WeeklyDays.Count -eq 0) { throw 'Weekly selected but no WeeklyDays provided.' }
    $dow = @()
    foreach ($d in $WeeklyDays) {
      $dow += [System.DayOfWeek]::Parse([System.DayOfWeek], [string]$d, $true)
    }
    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $dow -At $t
  }
  Default {
    $t = $StartTime
    if ($t -lt (Get-Date)) { $t = (Get-Date).AddMinutes(1) }
    $trigger = New-ScheduledTaskTrigger -Once -At $t
  }
}
if ($RandomDelayMin -gt 0) { $trigger.RandomDelay = [timespan]::FromMinutes($RandomDelayMin) }

# Build action
$psExe = (Get-Command powershell.exe).Source
if ([string]::IsNullOrWhiteSpace($CliArguments)) {
  $psArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`""
} else {
  $psArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`" $CliArguments"
}
$action = New-ScheduledTaskAction -Execute $psExe -Argument $psArgs

# Principal
if ($RunAsSystem) {
  $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount
} else {
  $principal = New-ScheduledTaskPrincipal -UserId $RunAsUser -LogonType Interactive
}
if ($RunWithHighest) { $principal.RunLevel = 'Highest' }

# Settings
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

# Register
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description $TaskDescription -Force | Out-Null
Write-Host "\nOK Scheduled task '$TaskName' registered!" -ForegroundColor Green
Write-Host "OK Next run: $t" -ForegroundColor Green
Write-Host "OK Command: $psExe $psArgs" -ForegroundColor White

