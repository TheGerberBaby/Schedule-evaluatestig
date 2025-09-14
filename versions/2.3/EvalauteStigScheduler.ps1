<#
Schedule-EvaluateStig.ps1
Creates/updates a Windows Scheduled Task to run Evaluate-STIG.ps1.
- Variables at the top for easy editing
- Defaults: run as current user, interactive, one-time trigger 1 minute from now
- Automatically handles schtasks 261 character limit
- With default Evaluate-STIG variables, first run will show TEST MODE popup until variables are set.
 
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
  [switch]$Unregister,
  [switch]$Gui,
  [string]$ScriptPathOverride
)
 
# If caller provided an explicit script path, apply it immediately so any early logic uses it
if ($PSBoundParameters.ContainsKey('ScriptPathOverride') -and -not [string]::IsNullOrWhiteSpace($ScriptPathOverride)) {
  $script:ScriptPath = $ScriptPathOverride
}

# Ensure STA for WinForms when launching the GUI (right-click Run can be non-STA)
if ($Gui -or ($PSBoundParameters.Count -eq 0)) {
  try {
    if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne [System.Threading.ApartmentState]::STA) {
      $psExe = (Get-Command powershell.exe).Source
      $argsList = @(
        '-NoProfile',
        '-STA',
        '-ExecutionPolicy','Bypass',
        '-File', ('"' + $PSCommandPath + '"'),
        '-Gui'
      )
      Start-Process -FilePath $psExe -ArgumentList $argsList -WindowStyle Normal | Out-Null
      return
    }
  } catch {
    # If we cannot relaunch, continue; Add-Type may still succeed if already STA
  }
}

# ========================
# OPTIONAL: BUILT-IN GUI (PowerShell 5.1, WinForms)
# - If launched without parameters or with -Gui, show a simple wizard to set variables
# - GUI writes values into script-scoped variables; defaults remain if GUI is cancelled
# ========================
try {
  if ($Gui -or ($PSBoundParameters.Count -eq 0)) {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop

    # Build Wizard
    $font = New-Object System.Drawing.Font('Segoe UI', 9)
    $bold = New-Object System.Drawing.Font('Segoe UI Semibold', 9)

    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Evaluate-STIG Scheduler — Setup'
    $form.StartPosition = 'CenterScreen'
    $form.Size = New-Object System.Drawing.Size(700, 560)
    $form.Font = $font

    function Add-Label([string]$t,[int]$x,[int]$y){ $l=New-Object System.Windows.Forms.Label; $l.Text=$t; $l.Location=New-Object System.Drawing.Point($x,$y); $l.AutoSize=$true; $l.Font=$bold; $form.Controls.Add($l); $l }
    function Add-Text([int]$x,[int]$y,[int]$w=520){ $t=New-Object System.Windows.Forms.TextBox; $t.Location=New-Object System.Drawing.Point($x,$y); $t.Size=New-Object System.Drawing.Size($w,26); $t.BorderStyle='FixedSingle'; $form.Controls.Add($t); $t }
    function Add-Multi([int]$x,[int]$y,[int]$w=520,[int]$h=48){ $t=New-Object System.Windows.Forms.TextBox; $t.Location=New-Object System.Drawing.Point($x,$y); $t.Size=New-Object System.Drawing.Size($w,$h); $t.Multiline=$true; $t.ScrollBars='Vertical'; $t.BorderStyle='FixedSingle'; $form.Controls.Add($t); $t }
    function Add-Num([int]$x,[int]$y){ $n=New-Object System.Windows.Forms.NumericUpDown; $n.Location=New-Object System.Drawing.Point($x,$y); $n.Size=New-Object System.Drawing.Size(100,26); $n.Maximum=100000; $form.Controls.Add($n); $n }
    function Add-DT([int]$x,[int]$y){ $d=New-Object System.Windows.Forms.DateTimePicker; $d.Location=New-Object System.Drawing.Point($x,$y); $d.Size=New-Object System.Drawing.Size(220,26); $d.Format='Custom'; $d.CustomFormat='yyyy-MM-dd HH:mm:ss'; $d.ShowUpDown=$true; $form.Controls.Add($d); $d }
    function Add-Check([string]$t,[int]$x,[int]$y){ $c=New-Object System.Windows.Forms.CheckBox; $c.Text=$t; $c.Location=New-Object System.Drawing.Point($x,$y); $c.AutoSize=$true; $form.Controls.Add($c); $c }

    $y=20
    Add-Label 'Task Name' 20 $y | Out-Null; $y+=22
    $uiTask = Add-Text 20 $y; $y+=36

    Add-Label 'Description' 20 $y | Out-Null; $y+=22
    $uiDesc = Add-Multi 20 $y 520 60; $y+=70

    Add-Label 'Evaluate-STIG Script Path (Evaluate-STIG.ps1)' 20 $y | Out-Null; $y+=22
    $uiScript = Add-Text 20 $y 480
    $btnBrowse = New-Object System.Windows.Forms.Button; $btnBrowse.Text='Browse…'; $btnBrowse.Location=New-Object System.Drawing.Point(510,$y); $btnBrowse.Size=New-Object System.Drawing.Size(80,26); $form.Controls.Add($btnBrowse); $y+=36
    $btnBrowse.Add_Click({ $ofd=New-Object System.Windows.Forms.OpenFileDialog; $ofd.Filter='PowerShell (*.ps1)|*.ps1|All files (*.*)|*.*'; if($ofd.ShowDialog() -eq 'OK'){ $uiScript.Text=$ofd.FileName } })

    Add-Label 'Trigger' 20 $y | Out-Null; $y+=22
    $rbOnce = New-Object System.Windows.Forms.RadioButton; $rbOnce.Text='Once'; $rbOnce.Location=New-Object System.Drawing.Point(20,$y); $form.Controls.Add($rbOnce)
    $rbDaily = New-Object System.Windows.Forms.RadioButton; $rbDaily.Text='Daily'; $rbDaily.Location=New-Object System.Drawing.Point(90,$y); $form.Controls.Add($rbDaily); $y+=28

    Add-Label 'Start Time' 20 $y | Out-Null; $y+=22
    $uiStart = Add-DT 20 $y; $y+=36

    Add-Label 'Random Delay (minutes)' 20 $y | Out-Null; $y+=22
    $uiDelay = Add-Num 20 $y; $y+=36

    Add-Label 'Run As' 20 $y | Out-Null; $y+=22
    $rbUser = New-Object System.Windows.Forms.RadioButton; $rbUser.Text='Current User (interactive)'; $rbUser.Location=New-Object System.Drawing.Point(20,$y); $form.Controls.Add($rbUser)
    $rbSystem = New-Object System.Windows.Forms.RadioButton; $rbSystem.Text='SYSTEM (no popups)'; $rbSystem.Location=New-Object System.Drawing.Point(230,$y); $form.Controls.Add($rbSystem); $y+=28

    $uiHighest = Add-Check 'Run with highest privileges' 20 $y; $y+=26

    Add-Label 'RunAsUser (used when Current User selected)' 20 $y | Out-Null; $y+=22
    $uiRunAs = Add-Text 20 $y; $y+=36

    Add-Label 'CLI Arguments passed to Evaluate-STIG.ps1' 20 $y | Out-Null; $y+=22
    $uiArgs = Add-Multi 20 $y 520 60; $y+=70

    $btnOK = New-Object System.Windows.Forms.Button; $btnOK.Text='OK'; $btnOK.Location=New-Object System.Drawing.Point(440, $y); $btnOK.Size=New-Object System.Drawing.Size(100,30); $form.Controls.Add($btnOK)
    $btnCancel = New-Object System.Windows.Forms.Button; $btnCancel.Text='Cancel'; $btnCancel.Location=New-Object System.Drawing.Point(550, $y); $btnCancel.Size=New-Object System.Drawing.Size(100,30); $form.Controls.Add($btnCancel)

    # Prefill sensible defaults matching script defaults
    $uiTask.Text   = 'Evaluate-STIG CLI'
    $uiDesc.Text   = 'Runs Evaluate-STIG.ps1 with org-defined defaults. Defaults show TEST MODE popup until variables are set.'
    $uiScript.Text = (Join-Path (Split-Path -Parent $PSCommandPath) 'Evaluate-STIG.ps1')
    $rbOnce.Checked = $true
    $uiStart.Value = (Get-Date).AddMinutes(1)
    $uiDelay.Value = [decimal]0
    $rbUser.Checked = $true
    $uiRunAs.Text = "$env:USERDOMAIN\$env:USERNAME"
    $uiHighest.Checked = $true
    $uiArgs.Text = ''

    $result = $null
    $btnOK.Add_Click({ $result = 'OK'; $form.Close() })
    $btnCancel.Add_Click({ $result = 'Cancel'; $form.Close() })

    [void]$form.ShowDialog()

    if ($result -eq 'OK') {
      # Write GUI selections into script-scoped variables; defaults below will not override
      $script:TaskName        = $uiTask.Text
      $script:TaskDescription = $uiDesc.Text
      $script:ScriptPath      = $uiScript.Text
      $script:TriggerType     = if ($rbDaily.Checked) { 'Daily' } else { 'Once' }
      $script:StartTime       = [datetime]$uiStart.Value
      $script:RandomDelayMin  = [int]$uiDelay.Value
      $script:RunAsSystem     = [bool]$rbSystem.Checked
      $script:RunAsUser       = if ($rbSystem.Checked) { "$env:USERDOMAIN\$env:USERNAME" } else { $uiRunAs.Text }
      $script:RunWithHighest  = [bool]$uiHighest.Checked
      $script:CliArguments    = $uiArgs.Text
    }
  }
}
catch {
  Write-Warning "GUI could not be displayed: $($_.Exception.Message)"
}

# ========================
# CONFIGURATION VARIABLES - EDIT THESE
# ========================
if (-not (Get-Variable -Name TaskName -Scope Script -ErrorAction SilentlyContinue)) {
  $script:TaskName = 'Evaluate-STIG CLI'
}
if (-not (Get-Variable -Name TaskDescription -Scope Script -ErrorAction SilentlyContinue)) {
  $script:TaskDescription = 'Runs Evaluate-STIG.ps1 with org-defined defaults. Defaults show TEST MODE popup until variables are set.'
}
 
# Path to the CLI script
if (-not (Get-Variable -Name ScriptPath -Scope Script -ErrorAction SilentlyContinue)) {
  $script:ScriptPath = Join-Path (Split-Path -Parent $PSCommandPath) 'Evaluate-STIG.ps1'
}
 
# When to run (default: one-time, 1 minute from now). Examples:
#  - One-time:    $TriggerType = 'Once'; $StartTime = (Get-Date).AddMinutes(1)
#  - Daily 2:00:  $TriggerType = 'Daily'; $StartTime = [datetime]::ParseExact('02:00','HH:mm',$null)
if (-not (Get-Variable -Name TriggerType -Scope Script -ErrorAction SilentlyContinue)) { $script:TriggerType = 'Once' }
if (-not (Get-Variable -Name StartTime -Scope Script -ErrorAction SilentlyContinue)) { $script:StartTime = (Get-Date).AddMinutes(1) }
if (-not (Get-Variable -Name RandomDelayMin -Scope Script -ErrorAction SilentlyContinue)) { $script:RandomDelayMin = 0 }
if (-not (Get-Variable -Name WeeklyDays -Scope Script -ErrorAction SilentlyContinue)) { $script:WeeklyDays = '' }
 
# Account to run under. For popups to be visible, run as the CURRENT USER (InteractiveToken).
# To run as SYSTEM (no popup visible), set $RunAsSystem = $true.
if (-not (Get-Variable -Name RunAsSystem -Scope Script -ErrorAction SilentlyContinue)) { $script:RunAsSystem = $false }
if (-not (Get-Variable -Name RunAsUser -Scope Script -ErrorAction SilentlyContinue)) { $script:RunAsUser = "$env:USERDOMAIN\$env:USERNAME" }
if (-not (Get-Variable -Name RunWithHighest -Scope Script -ErrorAction SilentlyContinue)) { $script:RunWithHighest = $true }
 
# ========================
# CLI ARGUMENTS FOR EVALUATE-STIG
# ========================
# Leave empty to use script defaults, or add your arguments like the example below:
# Example: '-ScanType Unclassified -VulnTimeout 15 -FileSearchTimeout 240 -Output CKL,CKLB,CombinedCKL -OutputPath C:\Users\Public\Documents\STIG_Compliance'
if (-not (Get-Variable -Name CliArguments -Scope Script -ErrorAction SilentlyContinue)) { $script:CliArguments = '' }
 
# ========================
# SCRIPT EXECUTION - DO NOT MODIFY BELOW
# ========================
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
 
# Handle unregister request
if ($Unregister) {
  if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "✓ Unregistered task '$TaskName'" -ForegroundColor Green
  } else {
    Write-Host "Task '$TaskName' not found." -ForegroundColor Yellow
  }
  return
}
 
# Verify script exists
if (!(Test-Path $ScriptPath)) { 
  throw "CLI script not found: $ScriptPath" 
}
 
Write-Host "Found Evaluate-STIG script at: $ScriptPath" -ForegroundColor Green
 
# Build command with correct quoting structure
# Format: powershell.exe -NoProfile -ExecutionPolicy Bypass -File "script.ps1" -args -go -here
if ($CliArguments -and -not [string]::IsNullOrWhiteSpace($CliArguments)) {
  $taskCmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`" $CliArguments"
  Write-Host "Using CLI arguments: $CliArguments" -ForegroundColor Cyan
} else {
  $taskCmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`""
  Write-Host "Using default settings (no CLI arguments)" -ForegroundColor Cyan
}

# Helper: Convert WeeklyDays into objects usable by both engines
function Convert-WeeklyDaysToObjects {
  param([string]$DaysCsv)
  $days = @(); $abbr = @()
  foreach ($d in ($DaysCsv -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
    switch -Regex ($d) {
      '^Mon' { $days += [System.DayOfWeek]::Monday;    $abbr += 'MON'; break }
      '^Tue' { $days += [System.DayOfWeek]::Tuesday;   $abbr += 'TUE'; break }
      '^Wed' { $days += [System.DayOfWeek]::Wednesday; $abbr += 'WED'; break }
      '^Thu' { $days += [System.DayOfWeek]::Thursday;  $abbr += 'THU'; break }
      '^Fri' { $days += [System.DayOfWeek]::Friday;    $abbr += 'FRI'; break }
      '^Sat' { $days += [System.DayOfWeek]::Saturday;  $abbr += 'SAT'; break }
      '^Sun' { $days += [System.DayOfWeek]::Sunday;    $abbr += 'SUN'; break }
      default {
        try {
          $enum = [System.DayOfWeek]::Parse([System.DayOfWeek], $d, $true)
          $days += $enum; $abbr += $enum.ToString().Substring(0,3).ToUpper()
        } catch {}
      }
    }
  }
  return [pscustomobject]@{ DayOfWeek = $days; Abbrev = $abbr }
}

# Build the trigger
switch ($TriggerType) {
  'Daily' {
    # If only a time is provided, schedule for next occurrence today/tomorrow
    $t = $StartTime
    if ($t -lt (Get-Date)) { 
      $t = (Get-Date -Hour $StartTime.Hour -Minute $StartTime.Minute -Second 0).AddDays(1) 
    }
    $trigger = New-ScheduledTaskTrigger -Daily -At $t
  }
  'Weekly' {
    $t = $StartTime
    if ($t -lt (Get-Date)) {
      $t = (Get-Date -Hour $StartTime.Hour -Minute $StartTime.Minute -Second 0).AddDays(1)
    }
    $wk = Convert-WeeklyDaysToObjects -DaysCsv $WeeklyDays
    if (-not $wk.DayOfWeek -or $wk.DayOfWeek.Count -eq 0) {
      throw 'Weekly trigger selected but no WeeklyDays were specified.'
    }
    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $wk.DayOfWeek -At $t
  }
  Default { # Once
    $t = $StartTime
    if ($t -lt (Get-Date)) { 
      $t = (Get-Date).AddMinutes(1) 
    }
    $trigger = New-ScheduledTaskTrigger -Once -At $t
  }
}
 
if ($RandomDelayMin -gt 0) { 
  $trigger.RandomDelay = [timespan]::FromMinutes($RandomDelayMin) 
}
 
# Display what we're about to create
Write-Host "`nCreating scheduled task..." -ForegroundColor Yellow
Write-Host "Task Name: $TaskName" -ForegroundColor White
Write-Host "Schedule: $TriggerType at $t" -ForegroundColor White
Write-Host "Command: $taskCmd" -ForegroundColor White
Write-Host "Command Length: $($taskCmd.Length) characters" -ForegroundColor White
 
# Determine which method to use based on command length
$usePowerShellMethod = $false
 
# Check command length - schtasks has a 261 character limit for /TR
if ($taskCmd.Length -gt 261) {
  Write-Host "`nCommand too long for schtasks ($($taskCmd.Length) chars > 261 limit)" -ForegroundColor Yellow
  Write-Host "Using PowerShell method..." -ForegroundColor Yellow
  $usePowerShellMethod = $true
} else {
  Write-Host "`nCommand fits schtasks limit, trying schtasks first..." -ForegroundColor Yellow
  # Prepare schtasks parameters
  if     ($TriggerType -eq 'Daily')  { $sc = 'DAILY' }
  elseif ($TriggerType -eq 'Weekly') { $sc = 'WEEKLY' }
  else                               { $sc = 'ONCE' }
  $st = $t.ToString('HH:mm')
  if ($sc -eq 'ONCE') { $sd = (Get-Date $t).ToString('MM/dd/yyyy') } else { $sd = $null }
 
  # Determine run level based on elevation
  $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if ($RunWithHighest -and $isAdmin) { $rl = 'HIGHEST' } else { $rl = 'LIMITED' }
 
  # Build schtasks arguments
  $baseArgs = @('/Create','/TN',"$TaskName",'/SC',"$sc",'/ST',"$st",'/TR',"$taskCmd",'/F')
  if ($rl -eq 'HIGHEST') { $baseArgs += @('/RL','HIGHEST') }
  if ($sd) { $baseArgs += @('/SD',"$sd") }
  if ($sc -eq 'WEEKLY') {
    $wk = Convert-WeeklyDaysToObjects -DaysCsv $WeeklyDays
    if ($wk.Abbrev -and $wk.Abbrev.Count -gt 0) {
      $baseArgs += @('/D', ($wk.Abbrev -join ','))
    } else {
      throw 'Weekly trigger selected but no WeeklyDays were specified for schtasks.'
    }
  }
 
  if ($RunAsSystem) {
    $baseArgs += @('/RU','SYSTEM')
    Write-Host "Task will run as SYSTEM (no popups visible)" -ForegroundColor Yellow
  } else {
    # /IT runs only when user is logged on and does not require password; specify current user
    $currentUser = "$env:USERDOMAIN\$env:USERNAME"
    $baseArgs += @('/RU',"$currentUser",'/IT')
    Write-Host "Task will run as current user (popups visible)" -ForegroundColor Yellow
  }
 
  # Attempt to create task via schtasks
  Write-Host "Registering task via schtasks..." -ForegroundColor Yellow
  try {
& schtasks @baseArgs | Out-Null
    if ($LASTEXITCODE -ne 0) {
      Write-Warning "schtasks failed with exit code $LASTEXITCODE. Falling back to PowerShell method."
      $usePowerShellMethod = $true
    }
  } catch {
    Write-Warning "schtasks failed with error: $($_.Exception.Message). Falling back to PowerShell method."
    $usePowerShellMethod = $true
  }
}
 
# Use PowerShell method if needed
if ($usePowerShellMethod) {
  Write-Host "Using PowerShell Register-ScheduledTask method..." -ForegroundColor Yellow
  # Build arguments for PowerShell method with correct structure
  $psExe = (Get-Command powershell.exe).Source
  if ($CliArguments -and -not [string]::IsNullOrWhiteSpace($CliArguments)) {
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`" $CliArguments"
  } else {
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`""
  }
 
  # Set up additional trigger properties
  if ($RandomDelayMin -gt 0) { 
    $trigger.RandomDelay = [timespan]::FromMinutes($RandomDelayMin) 
  }
 
  # Create the action
  $action = New-ScheduledTaskAction -Execute $psExe -Argument $arguments
 
  # Create principal (user context)
  if ($RunAsSystem) {
    $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount
    if ($RunWithHighest) {
      $principal.RunLevel = "Highest"
    }
  } else {
    $principal = New-ScheduledTaskPrincipal -UserId $RunAsUser -LogonType Interactive
    if ($RunWithHighest) {
      $principal.RunLevel = "Highest"
    }
  }
 
  # Create settings
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
 
  try {
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description $TaskDescription -Force | Out-Null
    Write-Host "`n✓ Scheduled task '$TaskName' registered via PowerShell method!" -ForegroundColor Green
    Write-Host "✓ Next run: $t" -ForegroundColor Green
    Write-Host "✓ Command: $psExe $arguments" -ForegroundColor White
  } catch {
    throw "PowerShell Register-ScheduledTask failed: $($_.Exception.Message)"
  }
} else {
  # schtasks succeeded
  Write-Host "`n🎉 SUCCESS!" -ForegroundColor Green
  Write-Host "✓ Scheduled task '$TaskName' registered via schtasks!" -ForegroundColor Green
  Write-Host "✓ Next run: $t" -ForegroundColor Green
}
 
# Final success message
Write-Host "`nTo manage this task:" -ForegroundColor Yellow
Write-Host "  • Open Task Scheduler and look for '$TaskName'" -ForegroundColor White
Write-Host "  • Or run: schtasks /query /tn `"$TaskName`"" -ForegroundColor White
Write-Host "  • To remove: .\$($MyInvocation.MyCommand.Name) -Unregister" -ForegroundColor White
Write-Host "  • To test: Right-click task in Task Scheduler → Run" -ForegroundColor White