<#
Schedule-EvaluateStig.ps1
Creates/updates a Windows Scheduled Task to run EvaluateStig-CLI.ps1.
- Variables at the top for easy editing
- Defaults: run as current user, interactive, one-time trigger 1 minute from now
- With default EvaluateStig-CLI variables, first run will show TEST MODE popup and write logs

Usage:
  # Edit variables below, then run:
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Schedule-EvaluateStig.ps1

  # Remove the task later:
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Schedule-EvaluateStig.ps1 -Unregister
#>

# ========================
# Parameters
# ========================
[CmdletBinding()]
param(
  [switch]$Unregister
)

# ========================
# Variables (edit for your environment)
# ========================
$TaskName        = 'Evaluate-STIG CLI'
$TaskDescription = 'Runs EvaluateStig-CLI.ps1 with org-defined defaults. Defaults show TEST MODE popup until variables are set.'

# Path to the CLI script
$ScriptPath      = Join-Path (Split-Path -Parent $PSCommandPath) 'EvaluateStig-CLI.ps1'
 

# When to run (default: one-time, 1 minute from now). Examples:
#  - One-time:    $TriggerType = 'Once'; $StartTime = (Get-Date).AddMinutes(1)
#  - Daily 2:00:  $TriggerType = 'Daily'; $StartTime = [datetime]::ParseExact('02:00','HH:mm',$null)
$TriggerType     = 'Once'   # 'Once' or 'Daily'
$StartTime       = (Get-Date).AddMinutes(1)
$RandomDelayMin  = 0        # minutes; set >0 to jitter start time

# Account to run under. For popups to be visible, run as the CURRENT USER (InteractiveToken).
# To run as SYSTEM (no popup visible), set $RunAsSystem = $true.
$RunAsSystem     = $false
$RunAsUser       = "$env:USERDOMAIN\$env:USERNAME"  # only used when $RunAsSystem is $false
$RunWithHighest  = $true

# Optional: additional CLI arguments (leave empty to use script defaults)
$CliArguments    = ''

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($Unregister) {
  if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "Unregistered task '$TaskName'"
  } else {
    Write-Host "Task '$TaskName' not found."
  }
  return
}

if (!(Test-Path $ScriptPath)) { throw "CLI script not found: $ScriptPath" }

# Build the action (as a command line for schtasks) with explicit escaped quotes
$psExe = (Get-Command powershell.exe).Source
$psExeQuoted = '"' + $psExe + '"'
$scriptQuoted = '"' + $ScriptPath + '"'
$taskCmd = "$psExeQuoted -NoProfile -ExecutionPolicy Bypass -File $scriptQuoted"
if ($CliArguments -and -not [string]::IsNullOrWhiteSpace($CliArguments)) { $taskCmd += ' ' + $CliArguments }

# Build the trigger
switch ($TriggerType) {
  'Daily' {
    # If only a time is provided, schedule for next occurrence today/tomorrow
    $t = $StartTime
    if ($t -lt (Get-Date)) { $t = (Get-Date -Hour $StartTime.Hour -Minute $StartTime.Minute -Second 0).AddDays(1) }
    $trigger = New-ScheduledTaskTrigger -Daily -At $t
  }
  Default { # Once
    $t = $StartTime
    if ($t -lt (Get-Date)) { $t = (Get-Date).AddMinutes(1) }
    $trigger = New-ScheduledTaskTrigger -Once -At $t
  }
}
if ($RandomDelayMin -gt 0) { $trigger.RandomDelay = [timespan]::FromMinutes($RandomDelayMin) }

# Register/update via schtasks (avoids PS 5.1 parameter set ambiguity and no password needed with /IT)
if ($TriggerType -eq 'Daily') { $sc = 'DAILY' } else { $sc = 'ONCE' }
$st = $t.ToString('HH:mm')
if ($sc -eq 'ONCE') { $sd = (Get-Date $t).ToString('MM/dd/yyyy') } else { $sd = $null }
# Determine run level based on elevation
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($RunWithHighest -and $isAdmin) { $rl = 'HIGHEST' } else { $rl = 'LIMITED' }

# Create or overwrite task
$baseArgs = @('/Create','/TN',"$TaskName",'/SC',"$sc",'/ST',"$st",'/TR',"$taskCmd",'/F')
if ($rl -eq 'HIGHEST') { $baseArgs += @('/RL','HIGHEST') }
if ($sd) { $baseArgs += @('/SD',"$sd") }

if ($RunAsSystem) {
  $baseArgs += @('/RU','SYSTEM')
} else {
  # /IT runs only when user is logged on and does not require password; specify current user
  $currentUser = "$env:USERDOMAIN\$env:USERNAME"
  $baseArgs += @('/RU',"$currentUser",'/IT')
}

Write-Host "Registering task via schtasks..."
& schtasks @baseArgs | Out-Null
if ($LASTEXITCODE -eq 0) {
  Write-Host "Scheduled task '$TaskName' registered."
  Write-Host "Runs: $TriggerType at $($t)"
  Write-Host "Action: $taskCmd"
  return
}

# Fallback path for environments where schtasks /Create is denied
Write-Warning "schtasks failed with exit code $LASTEXITCODE. Falling back to Register-ScheduledTask for current user."

$action = New-ScheduledTaskAction -Execute $psExe -Argument ("-NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`"" + ($(if ($CliArguments){' ' + $CliArguments}else{''})))
try {
  Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Description $TaskDescription -Force | Out-Null
  Write-Host "Scheduled task '$TaskName' registered via Register-ScheduledTask."
  Write-Host "Runs: $TriggerType at $($t)"
  Write-Host "Action: $psExe -NoProfile -ExecutionPolicy Bypass -File \"$ScriptPath\" $CliArguments"
} catch {
  throw "Both schtasks and Register-ScheduledTask failed: $($_.Exception.Message)"
}
