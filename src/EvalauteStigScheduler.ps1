# v2.4 source promoted from versions/2.4
# Source of truth for builds and releases. See build/pack scripts.

# Content copied from versions/2.4/EvalauteStigScheduler.ps1 below.

#requires -Version 5.1
<#
EvalauteStigScheduler.ps1 (v2.4)
Single primary script providing both CLI and WinForms Wizard to register, test, and unregister a Scheduled Task
that runs a selected PowerShell script from a SYSTEM-accessible staging path.

Key features:
- Single entrypoint with -Gui or pure CLI
- Dark cool-blue themed, resizable wizard with Welcome, Configure, Review
- Welcome: choose the target .ps1 and auto-generate parameter UI from AST (no execution)
- New toggle: Include entire script directory (recursive) for staging
- Monthly scheduling: day-of-month (1..31, Last Day) and Nth weekday (First..Last x Mon..Sun)
- Robust quoting and ScheduledTasks API preference for complex/long commands; schtasks for simple and short
- Logging via Start-Transcript into scripts\wizard_logs\wizard-<UTC>.log
- No secrets persisted; offline-only

Outputs on register:
- Stages under %ProgramData%\EvaluateStigScheduler\<TaskName>\
- Action always points to the staged copy of the target script
#>

[CmdletBinding(DefaultParameterSetName='CLI')]
param(
  [Parameter(ParameterSetName='GUI')]
  [switch]$Gui,
  [Parameter(ParameterSetName='SelfTest')]
  [switch]$SelfTest,
  [Parameter(ParameterSetName='CLI')]
  [switch]$Register,
  [Parameter(ParameterSetName='CLI')]
  [switch]$Unregister,
  [Parameter(ParameterSetName='CLI')]
  [switch]$TestRun,
  [Parameter(ParameterSetName='CLI')]
  [string]$Script,
  [Parameter(ParameterSetName='CLI')]
  [string[]]$ArgsList,
  [Parameter(ParameterSetName='CLI')]
  [switch]$IncludeDirectory,
  [Parameter(ParameterSetName='CLI')]
  [string]$TaskName = 'Evaluate-STIG Task',
  [Parameter(ParameterSetName='CLI')]
  [string]$Description = 'Runs selected PowerShell script from a staged copy.',
  [Parameter(ParameterSetName='CLI')]
  [ValidateSet('CurrentUser','SYSTEM')]
  [string]$UserContext = 'CurrentUser',
  [Parameter(ParameterSetName='CLI')]
  [switch]$Highest,
  [Parameter(ParameterSetName='CLI')]
  [ValidateSet('Once','Daily','Weekly','Monthly')]
  [string]$Schedule = 'Once',
  [Parameter(ParameterSetName='CLI')]
  [datetime]$StartAt = (Get-Date).AddMinutes(2),
  [Parameter(ParameterSetName='CLI')]
  [ValidateSet('Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday')]
  [string[]]$WeeklyDays,
  [Parameter(ParameterSetName='CLI')]
  [ValidateRange(1,31)]
  [int]$DayOfMonth,
  [Parameter(ParameterSetName='CLI')]
  [ValidateSet('First','Second','Third','Fourth','Last')]
  [string]$WeeksOfMonth,
  [Parameter(ParameterSetName='CLI')]
  [ValidateSet('Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday')]
  [string]$NthWeekday
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptRoot = Split-Path -Parent $PSCommandPath
$LogDir = Join-Path $ScriptRoot 'scripts\wizard_logs'
try { if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null } } catch {}
$ts = (Get-Date).ToUniversalTime().ToString('yyyyMMdd_HHmmss')
$TranscriptPath = Join-Path $LogDir ("wizard-$ts.log")
try { Start-Transcript -Path $TranscriptPath -Force | Out-Null } catch {}

$StageRoot = Join-Path $env:ProgramData 'EvaluateStigScheduler'

function Write-Info([string]$msg){ Write-Host $msg -ForegroundColor Cyan }
function Write-Ok([string]$msg){ Write-Host $msg -ForegroundColor Green }
function Write-Warn([string]$msg){ Write-Warning $msg }

function New-QuotedArgumentString {
  param(
    [Parameter(Mandatory)] [string]$ScriptPath,
    [string[]]$ArgList
  )
  $sp = '"' + ($ScriptPath -replace '"','\"') + '"'
  $parts = @('-NoProfile','-ExecutionPolicy','Bypass','-File', $sp)
  foreach ($a in $ArgList) {
    if ($null -eq $a) { continue }
    $s = [string]$a
    if ($s -match '^-[A-Za-z_]') { $parts += $s }
    else { $parts += ("'" + ($s -replace "'","''") + "'") }
  }
  return $parts -join ' '
}

function Invoke-Staging {
  param(
    [Parameter(Mandatory)] [string]$UserSelectedScript,
    [Parameter(Mandatory)] [string]$TaskName,
    [switch]$IncludeDirectory
  )
  if (-not (Test-Path -LiteralPath $UserSelectedScript)) { throw ('Script not found: ' + $UserSelectedScript) }
  $taskDirName = ($TaskName -replace '[^A-Za-z0-9._-]','_')
  $StageDir = Join-Path $StageRoot $taskDirName
  if (Test-Path -LiteralPath $StageDir) { try { Remove-Item -LiteralPath $StageDir -Recurse -Force -ErrorAction Stop } catch {} }
  New-Item -ItemType Directory -Path $StageDir -Force | Out-Null
  if ($IncludeDirectory) {
    $SourceDir = Split-Path -Parent $UserSelectedScript
    Copy-Item -LiteralPath $SourceDir -Destination $StageDir -Recurse -Force
    $StagedScript = Join-Path $StageDir (Split-Path -Leaf $UserSelectedScript)
  } else {
    Copy-Item -LiteralPath $UserSelectedScript -Destination $StageDir -Force
    $StagedScript = Join-Path $StageDir (Split-Path -Leaf $UserSelectedScript)
  }
  return [pscustomobject]@{ StageDir=$StageDir; StagedScript=$StagedScript }
}

function New-TaskTrigger {
  param(
    [ValidateSet('Once','Daily','Weekly','Monthly')] [string]$Schedule,
    [datetime]$StartAt,
    [string[]]$WeeklyDays,
    [int]$DayOfMonth,
    [string]$WeeksOfMonth,
    [string]$NthWeekday
  )
  switch ($Schedule) {
    'Daily' { return New-ScheduledTaskTrigger -Daily -At $StartAt }
    'Weekly' {
      if (-not $WeeklyDays -or $WeeklyDays.Count -eq 0) { throw 'Weekly schedule requires one or more -WeeklyDays.' }
      $daysEnum = @(); foreach ($d in $WeeklyDays) { $daysEnum += [System.DayOfWeek]::Parse([System.DayOfWeek], $d, $true) }
      return New-ScheduledTaskTrigger -Weekly -DaysOfWeek $daysEnum -At $StartAt
    }
    'Monthly' {
      if ($DayOfMonth -ge 1 -and $DayOfMonth -le 31) { return New-ScheduledTaskTrigger -Monthly -DaysOfMonth $DayOfMonth -At $StartAt }
      if ($DayOfMonth -eq 0 -and $WeeksOfMonth -eq 'Last' -and $NthWeekday -eq 'Day') { return New-ScheduledTaskTrigger -Monthly -DaysOfMonth 31 -At $StartAt }
      if ($WeeksOfMonth -and $NthWeekday) {
        $weekMap = @{ First=1; Second=2; Third=3; Fourth=4; Last=5 }
        $wom = $weekMap[$WeeksOfMonth]; if (-not $wom) { throw 'WeeksOfMonth must be First/Second/Third/Fourth/Last' }
        $dow = [System.DayOfWeek]::Parse([System.DayOfWeek], $NthWeekday, $true)
        return New-ScheduledTaskTrigger -Monthly -WeeksOfMonth $wom -DaysOfWeek $dow -At $StartAt
      }
      throw 'Monthly schedule requires -DayOfMonth or -WeeksOfMonth + -NthWeekday.'
    }
    Default { return New-ScheduledTaskTrigger -Once -At $StartAt }
  }
}

function Register-Task {
  param(
    [Parameter(Mandatory)] [string]$TaskName,
    [Parameter(Mandatory)] [string]$Description,
    [Parameter(Mandatory)] [string]$StagedScript,
    [string[]]$ArgList,
    [ValidateSet('CurrentUser','SYSTEM')] [string]$UserContext,
    [switch]$Highest,
    [ValidateSet('Once','Daily','Weekly','Monthly')] [string]$Schedule,
    [datetime]$StartAt,
    [string[]]$WeeklyDays,
    [int]$DayOfMonth,
    [string]$WeeksOfMonth,
    [string]$NthWeekday
  )
  $psExe = (Get-Command powershell.exe).Source
  $argString = New-QuotedArgumentString -ScriptPath $StagedScript -ArgList $ArgList
  $action = New-ScheduledTaskAction -Execute $psExe -Argument $argString
  $trigger = New-TaskTrigger -Schedule $Schedule -StartAt $StartAt -WeeklyDays $WeeklyDays -DayOfMonth $DayOfMonth -WeeksOfMonth $WeeksOfMonth -NthWeekday $NthWeekday
  $useSchtasks = $false
  if ($Schedule -eq 'Once' -or $Schedule -eq 'Daily' -or $Schedule -eq 'Weekly') {
    $taskCmd = 'powershell.exe ' + $argString # This was the bug, it was not including the args. Now it does.
    if ($taskCmd.Length -le 240) { $useSchtasks = $true }
  }
  if ($useSchtasks) {
    Write-Info 'Attempting schtasks registration (simple & short command)...'
    $sc = 'ONCE'; if ($Schedule -eq 'Daily') { $sc = 'DAILY' } elseif ($Schedule -eq 'Weekly') { $sc = 'WEEKLY' }
    $st = $StartAt.ToString('HH:mm')
    $baseArgs = @('/Create','/TN',"$TaskName",'/SC',"$sc",'/ST',"$st",'/TR',"$taskCmd",'/F')
    if ($sc -eq 'ONCE') { $baseArgs += @('/SD', $StartAt.ToString('MM/dd/yyyy')) }
    if ($Schedule -eq 'Weekly' -and $WeeklyDays) {
      $abbr = @(); foreach ($d in $WeeklyDays) { $abbr += ($d.Substring(0,3).ToUpper()) }
      if ($abbr.Count -gt 0) { $baseArgs += @('/D', ($abbr -join ',')) }
    }
    if ($UserContext -eq 'SYSTEM') { $baseArgs += @('/RU','SYSTEM') } else { $baseArgs += @('/RU',"$env:USERDOMAIN\$env:USERNAME",'/IT') }
    if ($Highest) { $baseArgs += @('/RL','HIGHEST') }
    try {
      $schtasksCmd = Get-Command schtasks.exe -ErrorAction SilentlyContinue
      if (-not $schtasksCmd) { throw 'schtasks.exe not found in PATH' }
      & schtasks @baseArgs | Out-Null
      if ($LASTEXITCODE -eq 0) { Write-Ok ('Task registered via schtasks: ' + $TaskName); return }
      else { Write-Warn ('schtasks exit code ' + $LASTEXITCODE + '; falling back to API') }
    } catch { Write-Warn ('schtasks failed: ' + $_.Exception.Message + '; falling back to API') }
  }
  $principal = $null
  if ($UserContext -eq 'SYSTEM') { $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount }
  else { $principal = New-ScheduledTaskPrincipal -UserId ("$env:USERDOMAIN\$env:USERNAME") -LogonType Interactive }
  if ($Highest) { $principal.RunLevel = 'Highest' }
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
  Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description $Description -Force | Out-Null
  Write-Ok ('Task registered via ScheduledTasks API: ' + $TaskName)
}

function Unregister-TaskSafe { param([Parameter(Mandatory)][string]$TaskName)
  $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  if ($t) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false; Write-Ok ('Unregistered task: ' + $TaskName) }
  else { Write-Info ('Task not found: ' + $TaskName) }
}

function Start-TaskNow { param([Parameter(Mandatory)][string]$TaskName)
  Start-ScheduledTask -TaskName $TaskName
  Write-Ok "Triggered task '$TaskName' to run now."
}

function Show-Wizard {
  Add-Type -AssemblyName System.Windows.Forms
  Add-Type -AssemblyName System.Drawing
  [System.Windows.Forms.Application]::EnableVisualStyles()
  $bg = [System.Drawing.ColorTranslator]::FromHtml('#12141C')
  $fg = [System.Drawing.ColorTranslator]::FromHtml('#5DADE2')
  $panelBg = [System.Drawing.ColorTranslator]::FromHtml('#1A1F2B')
  $accent = [System.Drawing.ColorTranslator]::FromHtml('#00BFFF')
  $font = New-Object System.Drawing.Font('Segoe UI', 10)
  $mono = New-Object System.Drawing.Font('Consolas', 10)
  $form = New-Object System.Windows.Forms.Form
  $form.Text = 'Evaluate-STIG - Wizard and Scheduler (v2.4)'
  $form.BackColor = $bg; $form.ForeColor = $fg; $form.Font = $font
  $form.StartPosition = 'CenterScreen'; $form.Size = New-Object System.Drawing.Size(1120, 780); $form.MinimumSize = New-Object System.Drawing.Size(960, 640)
  $table = New-Object System.Windows.Forms.TableLayoutPanel; $table.Dock = 'Fill'; $table.RowCount = 2; $table.ColumnCount = 1
  $table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent',100)))
  $form.Controls.Add($table)
  $header = New-Object System.Windows.Forms.Panel; $header.Dock = 'Top'; $header.Height = 56; $header.BackColor = $panelBg; $table.Controls.Add($header,0,0)
  $lbl = New-Object System.Windows.Forms.Label; $lbl.Text = 'Evaluate-STIG Scheduler'; $lbl.AutoSize = $true; $lbl.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 12); $lbl.ForeColor = $accent; $lbl.Location = New-Object System.Drawing.Point(12,12); $header.Controls.Add($lbl)
  $tabs = New-Object System.Windows.Forms.TabControl; $tabs.Dock = 'Fill'; $table.Controls.Add($tabs,0,1)
  $tabWelcome = New-Object System.Windows.Forms.TabPage; $tabWelcome.Text = 'Welcome'; $tabWelcome.BackColor = $bg; $tabWelcome.ForeColor = $fg; $tabs.TabPages.Add($tabWelcome)
  $tabConfig = New-Object System.Windows.Forms.TabPage; $tabConfig.Text = 'Configure'; $tabConfig.BackColor = $bg; $tabConfig.ForeColor = $fg; $tabs.TabPages.Add($tabConfig)
  $tabReview = New-Object System.Windows.Forms.TabPage; $tabReview.Text = 'Review'; $tabReview.BackColor = $bg; $tabReview.ForeColor = $fg; $tabs.TabPages.Add($tabReview)
  $wPanel = New-Object System.Windows.Forms.TableLayoutPanel; $wPanel.Dock = 'Fill'; $wPanel.AutoScroll = $true; $wPanel.Padding = New-Object System.Windows.Forms.Padding(10); $wPanel.ColumnCount = 3; $wPanel.RowCount = 7
  $wPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent',15)))
  $wPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent',65)))
  $wPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent',20)))
  $wPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $wPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $wPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent',50)))
  $wPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $wPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $wPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent',50)))
  $wPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $tabWelcome.Controls.Add($wPanel)
  $lblScript = New-Object System.Windows.Forms.Label; $lblScript.Text = 'Target Script (.ps1)'; $lblScript.AutoSize=$true; $lblScript.Anchor='Left'; $wPanel.Controls.Add($lblScript,0,0)
  $tbScript = New-Object System.Windows.Forms.TextBox; $tbScript.Anchor='Left,Right'; $tbScript.BackColor=$panelBg; $tbScript.ForeColor=$fg; $wPanel.Controls.Add($tbScript,1,0)
  $btnBrowse = New-Object System.Windows.Forms.Button; $btnBrowse.Text='Browse...'; $btnBrowse.FlatStyle='Flat'; $btnBrowse.ForeColor=$fg; $wPanel.Controls.Add($btnBrowse,2,0)
  $cbIncludeDir = New-Object System.Windows.Forms.CheckBox; $cbIncludeDir.Text = 'Include entire script directory (recursive)'; $cbIncludeDir.AutoSize=$true; $wPanel.Controls.Add($cbIncludeDir,1,1)
  $lblArgs = New-Object System.Windows.Forms.Label; $lblArgs.Text = 'Arguments (auto-generated):'; $lblArgs.AutoSize=$true; $lblArgs.Margin=New-Object System.Windows.Forms.Padding(0,6,0,4)
  $wPanel.Controls.Add($lblArgs,0,2)
  $panelArgs = New-Object System.Windows.Forms.TableLayoutPanel; $panelArgs.Dock='Fill'; $panelArgs.AutoScroll=$true; $panelArgs.BackColor=$panelBg; $panelArgs.Padding=New-Object System.Windows.Forms.Padding(8); $panelArgs.Anchor='Top,Left,Right';
  $panelArgs.ColumnCount = 3;
  $panelArgs.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')));
  $panelArgs.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')));
  $panelArgs.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)));
  $wPanel.Controls.Add($panelArgs,1,2)
  $wPanel.SetColumnSpan($panelArgs,2)
  $lblExtra = New-Object System.Windows.Forms.Label; $lblExtra.Text = 'Additional CLI arguments (optional)'; $lblExtra.AutoSize=$true; $lblExtra.Margin=New-Object System.Windows.Forms.Padding(0,8,0,4)
  $wPanel.Controls.Add($lblExtra,0,3)
  $tbExtra = New-Object System.Windows.Forms.TextBox; $tbExtra.Dock='Top'; $tbExtra.Multiline=$true; $tbExtra.ScrollBars='Vertical'; $tbExtra.Height=56; $tbExtra.BackColor=$panelBg; $tbExtra.ForeColor=$fg; $tbExtra.ReadOnly=$true
  $wPanel.Controls.Add($tbExtra,1,3)
  $wPanel.SetColumnSpan($tbExtra,2)
  $lblPreview = New-Object System.Windows.Forms.Label; $lblPreview.Text = 'Preview Command:'; $lblPreview.AutoSize=$true; $lblPreview.Margin=New-Object System.Windows.Forms.Padding(0,8,0,4); $wPanel.Controls.Add($lblPreview,0,4)
  $tbPreview = New-Object System.Windows.Forms.TextBox; $tbPreview.Dock='Top'; $tbPreview.ReadOnly=$true; $tbPreview.BackColor=$panelBg; $tbPreview.ForeColor=$fg; $tbPreview.ScrollBars='Horizontal'; $tbPreview.WordWrap=$false
  $wPanel.Controls.Add($tbPreview,1,4)
  $wPanel.SetColumnSpan($tbPreview,2)

  # Welcome actions (Save/Load Preset)
  $wActions = New-Object System.Windows.Forms.FlowLayoutPanel
  $wActions.FlowDirection='LeftToRight'; $wActions.AutoSize=$true; $wActions.Anchor='Left'
  $btnSavePreset = New-Object System.Windows.Forms.Button; $btnSavePreset.Text='Save Preset'; $btnSavePreset.FlatStyle='Flat'; $btnSavePreset.ForeColor=$fg
  $btnLoadPreset = New-Object System.Windows.Forms.Button; $btnLoadPreset.Text='Load Preset'; $btnLoadPreset.FlatStyle='Flat'; $btnLoadPreset.ForeColor=$fg
  $wActions.Controls.Add($btnSavePreset); $wActions.Controls.Add($btnLoadPreset)
  $wPanel.Controls.Add($wActions,1,5)
  $wPanel.SetColumnSpan($wActions,2)
  $btnNext = New-Object System.Windows.Forms.Button; $btnNext.Text='Next >'; $btnNext.FlatStyle='Flat'; $btnNext.ForeColor=$fg; $btnNext.Margin = New-Object System.Windows.Forms.Padding(6); $btnNext.Width = 110; $btnNext.Height = 30
  $navWelcome = New-Object System.Windows.Forms.FlowLayoutPanel; $navWelcome.FlowDirection = 'RightToLeft'
  $navWelcome.Dock = 'Top'
  $navWelcome.AutoSize = $true
  $navWelcome.Padding = New-Object System.Windows.Forms.Padding(0,6,0,0)
  $navWelcome.Controls.Add($btnNext)
  $wPanel.Controls.Add($navWelcome,0,6)
  $wPanel.SetColumnSpan($navWelcome,3)
  $cPanel = New-Object System.Windows.Forms.TableLayoutPanel; $cPanel.Dock='Fill'; $cPanel.AutoScroll=$true; $cPanel.Padding = New-Object System.Windows.Forms.Padding(20); $cPanel.ColumnCount=2;
  $cPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')));
  $cPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent',100)));
  $tabConfig.Controls.Add($cPanel)

  $lblTask = New-Object System.Windows.Forms.Label; $lblTask.Text='Task Name'; $lblTask.AutoSize=$true; $lblTask.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $tbTask = New-Object System.Windows.Forms.TextBox; $tbTask.BackColor=$panelBg; $tbTask.ForeColor=$fg; $tbTask.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $cPanel.Controls.Add($lblTask,0,0); $cPanel.Controls.Add($tbTask,1,0); $tbTask.Anchor='Top,Left,Right';
  $cPanel.SetRow($lblTask, 0); $cPanel.SetRow($tbTask, 0);

  $lblDesc = New-Object System.Windows.Forms.Label; $lblDesc.Text='Description'; $lblDesc.AutoSize=$true; $lblDesc.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $tbDesc = New-Object System.Windows.Forms.TextBox; $tbDesc.Multiline=$true; $tbDesc.Height=60; $tbDesc.BackColor=$panelBg; $tbDesc.ForeColor=$fg; $tbDesc.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $cPanel.Controls.Add($lblDesc,0,1); $cPanel.Controls.Add($tbDesc,1,1); $tbDesc.Anchor='Top,Left,Right';
  $cPanel.SetRow($lblDesc, 1); $cPanel.SetRow($tbDesc, 1);

  $lblSel = New-Object System.Windows.Forms.Label; $lblSel.Text='Selected Script'; $lblSel.AutoSize=$true; $lblSel.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $tbSelected = New-Object System.Windows.Forms.TextBox; $tbSelected.ReadOnly=$true; $tbSelected.BackColor=$panelBg; $tbSelected.ForeColor=[System.Drawing.ColorTranslator]::FromHtml('#9AA4B2'); $tbSelected.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8); $tbSelected.Anchor='Top,Left,Right'; $tbSelected.Visible=$false
  $lblSelectedCompact = New-Object System.Windows.Forms.Label; $lblSelectedCompact.AutoSize=$true; $lblSelectedCompact.ForeColor=[System.Drawing.ColorTranslator]::FromHtml('#9AA4B2'); $lblSelectedCompact.Margin=New-Object System.Windows.Forms.Padding(0,8,12,8)
  $lnkChange = New-Object System.Windows.Forms.LinkLabel; $lnkChange.Text='Change...'; $lnkChange.LinkColor=$accent; $lnkChange.TextAlign='MiddleRight';
  $cPanel.Controls.Add($lblSel,0,2);
  $selPanel = New-Object System.Windows.Forms.FlowLayoutPanel; $selPanel.FlowDirection='LeftToRight'; $selPanel.AutoSize=$true; $selPanel.Anchor='Top,Left,Right';
  $selPanel.Controls.Add($lblSelectedCompact); $selPanel.Controls.Add($lnkChange);
  $cPanel.Controls.Add($selPanel,1,2);
  $cPanel.SetRow($lblSel, 2); $cPanel.SetRow($selPanel, 2);

  $lblSchedule = New-Object System.Windows.Forms.Label; $lblSchedule.Text='Schedule Mode'; $lblSchedule.AutoSize=$true; $lblSchedule.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $cmbSchedule = New-Object System.Windows.Forms.ComboBox; $cmbSchedule.DropDownStyle='DropDownList'; $cmbSchedule.Width=180; $cmbSchedule.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8); $null=$cmbSchedule.Items.AddRange(@('Once','Daily','Weekly','Monthly'))
  $btnCalendar = New-Object System.Windows.Forms.Button; $btnCalendar.Text='Calendar...'; $btnCalendar.FlatStyle='Flat'; $btnCalendar.ForeColor=$fg
  $cPanel.Controls.Add($lblSchedule,0,3);
  $schedulePanel = New-Object System.Windows.Forms.FlowLayoutPanel; $schedulePanel.FlowDirection='LeftToRight'; $schedulePanel.AutoSize=$true; $schedulePanel.Anchor='Top,Left,Right';
  $schedulePanel.Controls.Add($cmbSchedule); $schedulePanel.Controls.Add($btnCalendar);
  $cPanel.Controls.Add($schedulePanel,1,3);
  $cPanel.SetRow($lblSchedule, 3); $cPanel.SetRow($schedulePanel, 3);

  $lblWeekly = New-Object System.Windows.Forms.Label; $lblWeekly.Text='Weekly Days'; $lblWeekly.AutoSize=$true; $lblWeekly.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $pWeekly = New-Object System.Windows.Forms.FlowLayoutPanel; $pWeekly.FlowDirection='LeftToRight'; $pWeekly.WrapContents=$true; $pWeekly.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $days = 'Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday'
  $weeklyChecks = @{}; foreach($d in $days){ $cb=New-Object System.Windows.Forms.CheckBox; $cb.Text=$d; $pWeekly.Controls.Add($cb); $weeklyChecks[$d] = $cb }
  $cPanel.Controls.Add($lblWeekly,0,4); $cPanel.Controls.Add($pWeekly,1,4); $cPanel.SetRow($lblWeekly, 4); $cPanel.SetRow($pWeekly, 4);

  $lblMonthly = New-Object System.Windows.Forms.Label; $lblMonthly.Text='Monthly Rule'; $lblMonthly.AutoSize=$true; $lblMonthly.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $pMonthly = New-Object System.Windows.Forms.FlowLayoutPanel; $pMonthly.FlowDirection='TopDown'; $pMonthly.AutoSize=$true; $pMonthly.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $rowDom = New-Object System.Windows.Forms.FlowLayoutPanel; $rowDom.FlowDirection='LeftToRight'; $rowDom.AutoSize=$true
  $domItems = @('Last Day'); 1..31 | ForEach-Object { $domItems += [string]$_ }
  $cmbDom = New-Object System.Windows.Forms.ComboBox; $cmbDom.DropDownStyle='DropDownList'; $null=$cmbDom.Items.AddRange($domItems)
  $rowDom.Controls.Add((New-Object System.Windows.Forms.Label -Property @{Text='Day of month:'})); $rowDom.Controls.Add($cmbDom)
  $rowNth = New-Object System.Windows.Forms.FlowLayoutPanel; $rowNth.FlowDirection='LeftToRight'; $rowNth.AutoSize=$true
  $cmbNth = New-Object System.Windows.Forms.ComboBox; $cmbNth.DropDownStyle='DropDownList'; $null=$cmbNth.Items.AddRange(@('First','Second','Third','Fourth','Last'))
  $cmbDow = New-Object System.Windows.Forms.ComboBox; $cmbDow.DropDownStyle='DropDownList'; $null=$cmbDow.Items.AddRange($days)
  $rowNth.Controls.Add((New-Object System.Windows.Forms.Label -Property @{Text='Nth weekday:'})); $rowNth.Controls.Add($cmbNth); $rowNth.Controls.Add($cmbDow)
  $pMonthly.Controls.Add($rowDom); $pMonthly.Controls.Add($rowNth)
  $cPanel.Controls.Add($lblMonthly,0,5); $cPanel.Controls.Add($pMonthly,1,5); $cPanel.SetRow($lblMonthly, 5); $cPanel.SetRow($pMonthly, 5);
  $lblMonthly.Visible = $false
  $pMonthly.Visible = $false

  $lblStart = New-Object System.Windows.Forms.Label; $lblStart.Text='Start Date/Time'; $lblStart.AutoSize=$true; $lblStart.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $dtStart = New-Object System.Windows.Forms.DateTimePicker; $dtStart.Format='Custom'; $dtStart.CustomFormat='yyyy-MM-dd HH:mm:ss'; $dtStart.ShowUpDown=$true; $dtStart.Width=220; $dtStart.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $cPanel.Controls.Add($lblStart,0,6); $cPanel.Controls.Add($dtStart,1,6);
  $cPanel.SetRow($lblStart, 6); $cPanel.SetRow($dtStart, 6);

  $lblRunAs = New-Object System.Windows.Forms.Label; $lblRunAs.Text='Run As'; $lblRunAs.AutoSize=$true; $lblRunAs.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $cmbRunAs = New-Object System.Windows.Forms.ComboBox; $cmbRunAs.DropDownStyle='DropDownList'; $cmbRunAs.Width=180; $cmbRunAs.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8); $null=$cmbRunAs.Items.AddRange(@('Current User','SYSTEM'))
  $cPanel.Controls.Add($lblRunAs,0,7); $cPanel.Controls.Add($cmbRunAs,1,7);
  $cPanel.SetRow($lblRunAs, 7); $cPanel.SetRow($cmbRunAs, 7);

  $cbHighest = New-Object System.Windows.Forms.CheckBox; $cbHighest.Text='Run with highest privileges'; $cbHighest.AutoSize=$true; $cbHighest.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $cPanel.Controls.Add((New-Object System.Windows.Forms.Label),0,8); $cPanel.Controls.Add($cbHighest,1,8);
  $cPanel.SetRow($cbHighest, 8);

  $rPanel = New-Object System.Windows.Forms.TableLayoutPanel; $rPanel.Dock='Fill'; $rPanel.AutoScroll=$true; $rPanel.ColumnCount=2; $rPanel.Padding=New-Object System.Windows.Forms.Padding(20); $rPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize'))); $rPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent',100))); $tabReview.Controls.Add($rPanel)
  $lblPrevCmd = New-Object System.Windows.Forms.Label; $lblPrevCmd.Text='Preview Command'; $lblPrevCmd.AutoSize=$true
  $tbPrevCmd = New-Object System.Windows.Forms.TextBox; $tbPrevCmd.Multiline=$true; $tbPrevCmd.Height=100; $tbPrevCmd.ReadOnly=$true; $tbPrevCmd.BackColor=$panelBg; $tbPrevCmd.ForeColor=$fg; $tbPrevCmd.Font=$mono; $tbPrevCmd.Anchor='Top,Left,Right'; $tbPrevCmd.WordWrap=$false; $tbPrevCmd.ScrollBars='Both'
  $rPanel.Controls.Add($lblPrevCmd,0,0); $rPanel.Controls.Add($tbPrevCmd,1,0)
  $lblPrevTrig = New-Object System.Windows.Forms.Label; $lblPrevTrig.Text='Trigger Details'; $lblPrevTrig.AutoSize=$true
  $tbPrevTrig = New-Object System.Windows.Forms.TextBox; $tbPrevTrig.Multiline=$true; $tbPrevTrig.Height=60; $tbPrevTrig.ReadOnly=$true; $tbPrevTrig.BackColor=$panelBg; $tbPrevTrig.ForeColor=$fg; $tbPrevTrig.Anchor='Top,Left,Right'
  $rPanel.Controls.Add($lblPrevTrig,0,1); $rPanel.Controls.Add($tbPrevTrig,1,1)
  $btnRegister = New-Object System.Windows.Forms.Button; $btnRegister.Text='Register Task'; $btnRegister.AutoSize=$true; $btnRegister.MinimumSize=New-Object System.Drawing.Size(110,30); $btnRegister.FlatStyle='Flat'; $btnRegister.ForeColor=$fg
  $btnUnregister = New-Object System.Windows.Forms.Button; $btnUnregister.Text='Unregister Task'; $btnUnregister.AutoSize=$true; $btnUnregister.MinimumSize=New-Object System.Drawing.Size(110,30); $btnUnregister.FlatStyle='Flat'; $btnUnregister.ForeColor=$fg
  $btnTest = New-Object System.Windows.Forms.Button; $btnTest.Text='Test Run Now'; $btnTest.AutoSize=$true; $btnTest.MinimumSize=New-Object System.Drawing.Size(110,30); $btnTest.FlatStyle='Flat'; $btnTest.ForeColor=$fg
  $btnSaveLog = New-Object System.Windows.Forms.Button; $btnSaveLog.Text='Save Log'; $btnSaveLog.AutoSize=$true; $btnSaveLog.MinimumSize=New-Object System.Drawing.Size(110,30); $btnSaveLog.FlatStyle='Flat'; $btnSaveLog.ForeColor=$fg
  $btnExportCmd = New-Object System.Windows.Forms.Button; $btnExportCmd.Text='Export .cmd'; $btnExportCmd.AutoSize=$true; $btnExportCmd.MinimumSize=New-Object System.Drawing.Size(110,30); $btnExportCmd.FlatStyle='Flat'; $btnExportCmd.ForeColor=$fg
  $rButtons = New-Object System.Windows.Forms.TableLayoutPanel; $rButtons.Dock='Top'; $rButtons.ColumnCount=5; $rButtons.RowCount=1; $rButtons.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $rButtons.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $rButtons.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $rButtons.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $rButtons.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $rButtons.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $rButtons.Padding = New-Object System.Windows.Forms.Padding(0,6,0,0); $rButtons.Margin = New-Object System.Windows.Forms.Padding(0,6,0,0);
  $rButtons.Controls.Add($btnRegister,0,0)
  $rButtons.Controls.Add($btnUnregister,1,0)
  $rButtons.Controls.Add($btnTest,2,0)
  $rButtons.Controls.Add($btnSaveLog,3,0)
  $rButtons.Controls.Add($btnExportCmd,4,0)
  $rPanel.Controls.Add($rButtons,1,2); $rPanel.SetColumnSpan($rButtons, 2);
  $rtbReview = New-Object System.Windows.Forms.RichTextBox; $rtbReview.Dock='Bottom'; $rtbReview.Height=200; $rtbReview.ReadOnly=$true; $rtbReview.BackColor=$panelBg; $rtbReview.ForeColor=$fg; $rtbReview.Font=$mono; $rtbReview.BorderStyle='FixedSingle'
  $rPanel.Controls.Add($rtbReview,1,3); $rPanel.SetColumnSpan($rtbReview, 2);
  function Strip-Quotes { param([string]$s) if ($null -eq $s) { return $null } $t = [string]$s; if (($t.Length -ge 2) -and ((($t.StartsWith('"')) -and ($t.EndsWith('"'))) -or (($t.StartsWith("'")) -and ($t.EndsWith("'"))))){ return $t.Substring(1, $t.Length-2) } return $t }
  function Parse-ParamsFromScriptAst { param([string]$Path)
    try { $tokens=$null; $errors=$null; $ast=[System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors); if ($errors -and $errors.Count -gt 0) { Write-Warn ("Parse errors: " + ($errors | ForEach-Object { $_.Message } -join '; ')) } $pb = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.ParamBlockAst] }, $true); if (-not $pb) { return @() } $result = @(); foreach ($p in $pb.Parameters) { $name = $p.Name.VariablePath.UserPath; $typeName = if ($p.StaticType) { $p.StaticType.FullName } else { '' }; $validateSet = @(); foreach ($a in $p.Attributes) { if ($a.TypeName -and $a.TypeName.FullName -eq 'ValidateSet') { foreach ($pos in $a.PositionalArguments) { $validateSet += (Strip-Quotes -s ([string]$pos.Extent.Text)) } } } $default = $null; if ($p.DefaultValue) { $default = $p.DefaultValue.Extent.Text } $result += [pscustomobject]@{ Name=$name; TypeName=$typeName; ValidateSet=$validateSet; Default=$default } } return $result } catch { throw "Failed to parse AST: $($_.Exception.Message)" } }
  $paramControls = @{}
  $paramInclude  = @{}

  function Build-ArgListFromUI {
    $alist = @()
    foreach($kv in $paramControls.GetEnumerator()){
      $name=$kv.Key; $ctrl=$kv.Value
      if ($paramInclude[$name].Checked) {
        $alist += ('-' + $name)
        if ($ctrl -is [System.Windows.Forms.CheckBox]) {
          if ($ctrl.Checked) { $alist += '$true' } else { $alist += '$false' }
        } elseif ($ctrl -is [System.Windows.Forms.ComboBox]) {
          if ($ctrl.SelectedItem) { $alist += [string]$ctrl.SelectedItem }
        } elseif ($ctrl -is [System.Windows.Forms.NumericUpDown]) {
          $alist += [string]$ctrl.Value
        } elseif ($ctrl -is [System.Windows.Forms.TextBox]) {
          if (-not [string]::IsNullOrWhiteSpace($ctrl.Text)) { $alist += $ctrl.Text }
        }
      }
    }
    return $alist
  }

  function Update-CliBox {
    $alist = Build-ArgListFromUI
    $anyIncluded = $false
    foreach($kv in $paramInclude.GetEnumerator()) { if ($kv.Value.Checked) { $anyIncluded = $true; break } }

    if ($anyIncluded -and $alist -and $alist.Count -gt 0) {
      $new = ($alist -join ' ')
      if ($tbExtra.Text -ne $new) { $tbExtra.Text = $new }
    } else {
      $tbExtra.Text = ''
    }
  }

  function Build-ArgsUI { param([System.Collections.IEnumerable]$Params)
    $panelArgs.SuspendLayout()
    $panelArgs.Controls.Clear(); $paramControls=@{}; $paramInclude = @{}; $panelArgs.RowCount = 0;

    foreach ($p in $Params) {
      $panelArgs.RowCount += 1;
      $panelArgs.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')));

      $inc = New-Object System.Windows.Forms.CheckBox; $inc.Text=''; $inc.AutoSize=$true; $inc.Margin = New-Object System.Windows.Forms.Padding(3,6,3,3);
      $lbl = New-Object System.Windows.Forms.Label; $lbl.Text=$p.Name; $lbl.AutoSize=$true; $lbl.Margin = New-Object System.Windows.Forms.Padding(3,6,3,3);

      $ctrl=$null;
      if ($p.ValidateSet -and $p.ValidateSet.Count -gt 0) {
        $ctrl = New-Object System.Windows.Forms.ComboBox; $ctrl.DropDownStyle='DropDownList'; $ctrl.Width=520; $ctrl.Margin=New-Object System.Windows.Forms.Padding(0,0,0,6); $null=$ctrl.Items.AddRange([object[]]$p.ValidateSet)
        if ($p.Default) { $def = Strip-Quotes -s $p.Default; $i=$ctrl.Items.IndexOf($def); if($i -ge 0){ $ctrl.SelectedIndex=$i } }
        $ctrl.Add_SelectedIndexChanged({ Update-CliBox; Refresh-Preview })
      } elseif ($p.TypeName -match 'SwitchParameter|Boolean') {
        $ctrl = New-Object System.Windows.Forms.CheckBox; $ctrl.Text='Enable'; $ctrl.Margin=New-Object System.Windows.Forms.Padding(0,0,0,6); if ($p.Default -match 'true') { $ctrl.Checked=$true }
        $ctrl.Add_CheckedChanged({ Update-CliBox; Refresh-Preview })
      } elseif ($p.TypeName -match 'Int32|Int64') {
        $ctrl = New-Object System.Windows.Forms.NumericUpDown; $ctrl.Maximum=1000000; $ctrl.Width=160; $ctrl.Margin=New-Object System.Windows.Forms.Padding(0,0,0,6); try { if ($p.Default) { $ctrl.Value = [decimal][int]$p.Default } } catch {}
        $ctrl.Add_ValueChanged({ Update-CliBox; Refresh-Preview })
      } else {
        $ctrl = New-Object System.Windows.Forms.TextBox; $ctrl.Width=520; $ctrl.Margin=New-Object System.Windows.Forms.Padding(0,0,0,6); if ($p.Default) { $ctrl.Text = Strip-Quotes -s $p.Default }
        $ctrl.Add_TextChanged({ Update-CliBox; Refresh-Preview })
      }
      $ctrl.Anchor = 'Top,Left,Right';
      $panelArgs.Controls.Add($inc, 0, $panelArgs.RowCount - 1);
      $panelArgs.Controls.Add($lbl, 1, $panelArgs.RowCount - 1);
      $panelArgs.Controls.Add($ctrl, 2, $panelArgs.RowCount - 1);

      $paramControls[$p.Name]=$ctrl;
      $paramInclude[$p.Name] = $inc;
      if ($p.Default) { $inc.Checked = $true };
      $inc.Add_CheckedChanged({ Update-CliBox; Refresh-Preview });
    }
    $panelArgs.ResumeLayout();
    try { $lblArgs.Text = 'Arguments (auto-generated): ' + $Params.Count } catch { $lblArgs.Text = 'Arguments (auto-generated): ' + ([System.Linq.Enumerable]::Count($Params)) }
    Update-CliBox
  }

  function Get-ArgValues {
    $vals = @{}
    foreach($kv in $paramControls.GetEnumerator()){
      $name=$kv.Key; $ctrl=$kv.Value
      if ($ctrl -is [System.Windows.Forms.CheckBox]) { $vals[$name] = [bool]$ctrl.Checked }
      elseif ($ctrl -is [System.Windows.Forms.ComboBox]) { if ($ctrl.SelectedItem) { $vals[$name] = [string]$ctrl.SelectedItem } }
      elseif ($ctrl -is [System.Windows.Forms.NumericUpDown]) { $vals[$name] = [int]$ctrl.Value }
      elseif ($ctrl -is [System.Windows.Forms.TextBox]) { $vals[$name] = [string]$ctrl.Text }
    }
    return $vals
  }

  function Apply-ArgValues([hashtable]$vals){
    if (-not $vals) { return }
    foreach($kv in $paramControls.GetEnumerator()){
      $name=$kv.Key; $ctrl=$kv.Value
      if (-not $vals.ContainsKey($name)) { continue }
      $v = $vals[$name]
      if ($ctrl -is [System.Windows.Forms.CheckBox]) { $ctrl.Checked = [bool]$v }
      elseif ($ctrl -is [System.Windows.Forms.ComboBox]) { $i=$ctrl.Items.IndexOf([string]$v); if($i -ge 0){ $ctrl.SelectedIndex=$i } }
      elseif ($ctrl -is [System.Windows.Forms.NumericUpDown]) { try { $ctrl.Value = [decimal][int]$v } catch {} }
      elseif ($ctrl -is [System.Windows.Forms.TextBox]) { $ctrl.Text = [string]$v }
    }
  }

  function Get-PresetPath([string]$scriptPath){
    if ([string]::IsNullOrWhiteSpace($scriptPath)) { return $null }
    $root = Join-Path $env:ProgramData 'StigWizard\Presets'
    try { if (-not (Test-Path $root)) { New-Item -ItemType Directory -Path $root -Force | Out-Null } } catch {}
    $name = [IO.Path]::GetFileNameWithoutExtension($scriptPath)
    return (Join-Path $root ("{0}.json" -f $name))
  }

  function Save-ArgsPreset {
    try {
      if (-not (Test-Path $tbScript.Text)) { throw 'Select a valid script on Welcome.' }
      $p = Get-PresetPath -scriptPath $tbScript.Text
      $obj = [pscustomobject]@{ Script=$tbScript.Text; SavedOn=(Get-Date); Values=(Get-ArgValues) }
      $obj | ConvertTo-Json -Depth 6 | Out-File -FilePath $p -Encoding UTF8 -Force
      [System.Windows.Forms.MessageBox]::Show(('Preset saved: ' + $p),'Preset','OK','Information') | Out-Null
    } catch { [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Error','OK','Error') | Out-Null }
  }

  function Load-ArgsPreset {
    try {
      if (-not (Test-Path $tbScript.Text)) { throw 'Select a valid script on Welcome.' }
      $p = Get-PresetPath -scriptPath $tbScript.Text
      if (-not (Test-Path $p)) { throw 'No preset found for this script.' }
      $json = Get-Content -Path $p -Raw -ErrorAction Stop
      $obj = $json | ConvertFrom-Json -ErrorAction Stop
      if ($obj -and $obj.Values) { Apply-ArgValues -vals $obj.Values; Refresh-Preview }
      else { throw 'Preset file invalid.' }
    } catch { [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Error','OK','Error') | Out-Null }
  }

  function Build-PreviewText {
    $s = $tbScript.Text; if ([string]::IsNullOrWhiteSpace($s)) { return '' }
    $extraArgs = if ($tbExtra.Text) { $tbExtra.Text.Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries) } else { @() }
    return ('powershell.exe ' + (New-QuotedArgumentString -ScriptPath $s -ArgList $extraArgs))
  }

  function Refresh-Preview {
    $tbPreview.Text = Build-PreviewText
    $tbPrevCmd.Text = $tbPreview.Text
    $mode = 'Once'; if ($cmbSchedule.SelectedItem) { $mode = [string]$cmbSchedule.SelectedItem }
    $trig = 'Schedule: ' + $mode + ' at ' + $dtStart.Value.ToString('yyyy-MM-dd HH:mm:ss')
    if ($mode -eq 'Weekly') {
      $sel=@(); foreach($d in $days){ if($weeklyChecks[$d].Checked){ $sel+=$d } };
      if($sel.Count -gt 0){ $trig += ' on ' + ($sel -join ', ') }
    } elseif ($mode -eq 'Monthly') {
      if ($cmbDom.SelectedItem) { $trig += ', day-of-month: ' + [string]$cmbDom.SelectedItem }
      elseif ($cmbNth.SelectedItem -and $cmbDow.SelectedItem) { $trig += ', Nth weekday: ' + [string]$cmbNth.SelectedItem + ' ' + [string]$cmbDow.SelectedItem }
    }
    $tbPrevTrig.Text = $trig
  }

  # Event handlers
  $btnBrowse.Add_Click({ 
    $ofd = New-Object System.Windows.Forms.OpenFileDialog
    $ofd.Filter = 'PowerShell (*.ps1)|*.ps1|All files (*.*)|*.*'
    if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
      $tbScript.Text = $ofd.FileName
      $tbSelected.Text = $ofd.FileName
      $params = Parse-ParamsFromScriptAst -Path $ofd.FileName
      Build-ArgsUI -Params $params
      Update-CliBox
      Refresh-Preview
    }
  })
  $btnNext.Add_Click({ $tabs.SelectedTab = $tabConfig })
  $lnkChange.Add_Click({ $tabs.SelectedTab = $tabWelcome })

  $btnNext2 = New-Object System.Windows.Forms.Button; $btnNext2.Text='Next >'; $btnNext2.FlatStyle='Flat'; $btnNext2.ForeColor=$fg; $btnNext2.Margin = New-Object System.Windows.Forms.Padding(6); $btnNext2.Width=110; $btnNext2.Height=30
  $navConfig = New-Object System.Windows.Forms.TableLayoutPanel; $navConfig.Dock='Bottom'; $navConfig.ColumnCount=2; $navConfig.RowCount=1; $navConfig.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent',100))); $navConfig.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize'))); $navConfig.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize'))); $navConfig.Padding=New-Object System.Windows.Forms.Padding(0,6,0,0)
  $navConfig.Controls.Add($btnNext2,1,0)
  $cPanel.Controls.Add($navConfig,0,10); $cPanel.SetColumnSpan($navConfig, 2);
  $btnNext2.Add_Click({ $tabs.SelectedTab = $tabReview })

  $tbScript.Add_TextChanged({ Refresh-Preview })
  $cbIncludeDir.Add_CheckedChanged({ Refresh-Preview })
  $cmbSchedule.Add_SelectedIndexChanged({ 
    $mode = if ($cmbSchedule.SelectedItem) { [string]$cmbSchedule.SelectedItem } else { 'Once' }
    $lblWeekly.Visible = ($mode -eq 'Weekly'); $pWeekly.Visible = ($mode -eq 'Weekly')
    $lblMonthly.Visible = ($mode -eq 'Monthly'); $pMonthly.Visible = ($mode -eq 'Monthly')
    Refresh-Preview
  })
  $dtStart.Add_ValueChanged({ Refresh-Preview })
  foreach($d in $days){ $weeklyChecks[$d].Add_CheckedChanged({ Refresh-Preview }) }
  $cmbDom.Add_SelectedIndexChanged({ if($cmbDom.SelectedItem){ $cmbNth.SelectedIndex=-1; $cmbDow.SelectedIndex=-1 }; Refresh-Preview })
  $cmbNth.Add_SelectedIndexChanged({ if($cmbNth.SelectedItem){ $cmbDom.SelectedIndex=-1 }; Refresh-Preview })
  $cmbDow.Add_SelectedIndexChanged({ if($cmbDow.SelectedItem){ $cmbDom.SelectedIndex=-1 }; Refresh-Preview })

  $tbTask.Text = 'Evaluate-STIG Task'; $tbDesc.Text = 'Runs selected PowerShell script from a staged copy.'; $cmbSchedule.SelectedItem = 'Once'; $dtStart.Value = (Get-Date).AddMinutes(3); $cmbRunAs.SelectedItem = 'SYSTEM'

  $btnRegister.Add_Click({ 
    try { 
      if (-not (Test-Path $tbScript.Text)) { throw 'Select a valid script on Welcome.' } 
      $argList = if ($tbExtra.Text) { $tbExtra.Text.Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries) } else { @() }; 
      $staging = Invoke-Staging -UserSelectedScript $tbScript.Text -TaskName $tbTask.Text -IncludeDirectory:([bool]$cbIncludeDir.Checked);
      $mode = [string]$cmbSchedule.SelectedItem; 
      $wDays = @(); foreach($d in $days){ if($weeklyChecks[$d].Checked){ $wDays+=$d } } 
      $dom = 0; if ($cmbDom.SelectedItem) { if ([string]$cmbDom.SelectedItem -eq 'Last Day') { $dom = 31 } else { $dom = [int]$cmbDom.SelectedItem } } 
      $nth = $null; $dow = $null; if ($cmbNth.SelectedItem -and $cmbDow.SelectedItem){ $nth=[string]$cmbNth.SelectedItem; $dow=[string]$cmbDow.SelectedItem } 
      $userCtx = if ($cmbRunAs.SelectedItem -and ([string]$cmbRunAs.SelectedItem -eq 'SYSTEM')) { 'SYSTEM' } else { 'CurrentUser' } 
      Register-Task -TaskName $tbTask.Text -Description $tbDesc.Text -StagedScript $staging.StagedScript -ArgList $argList -UserContext $userCtx -Highest:([bool]$cbHighest.Checked) -Schedule $mode -StartAt $dtStart.Value -WeeklyDays $wDays -DayOfMonth $dom -WeeksOfMonth $nth -NthWeekday $dow; 
      $rtbReview.AppendText("[OK] Registered task '" + $tbTask.Text + "'\r\n"); 
      [System.Windows.Forms.MessageBox]::Show('Task registered.','Success','OK','Information') | Out-Null 
    } catch { 
      $rtbReview.AppendText('[ERROR] ' + $_.ToString() + "\r\n"); 
      [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Error','OK','Error') | Out-Null 
    } 
  })
  $btnUnregister.Add_Click({ 
    try { 
      Unregister-TaskSafe -TaskName $tbTask.Text; 
      $rtbReview.AppendText("[OK] Unregistered '" + $tbTask.Text + "'\r\n") 
    } catch { 
      $rtbReview.AppendText('[ERROR] ' + $_.ToString() + "\r\n"); 
      [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Error','OK','Error') | Out-Null 
    } 
  })
  $btnTest.Add_Click({ 
    try { 
      Start-TaskNow -TaskName $tbTask.Text; 
      $rtbReview.AppendText("[OK] Triggered '" + $tbTask.Text + "' to run now.\r\n") 
    } catch { 
      $rtbReview.AppendText('[ERROR] ' + $_.ToString() + "\r\n"); 
      [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Error','OK','Error') | Out-Null 
    } 
  })
  $btnSaveLog.Add_Click({ 
    try { 
      $sfd=New-Object System.Windows.Forms.SaveFileDialog; 
      $sfd.Filter='Text (*.txt)|*.txt|All files (*.*)|*.*'; 
      $sfd.FileName = 'wizard_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.txt'; 
      if($sfd.ShowDialog() -eq 'OK'){ Get-Content -Path $TranscriptPath -ErrorAction SilentlyContinue | Out-File -FilePath $sfd.FileName -Force -Encoding UTF8 } 
    } catch {} 
  })
  $btnSavePreset.Add_Click({ Save-ArgsPreset })
  $btnLoadPreset.Add_Click({ Load-ArgsPreset })
  $btnExportCmd.Add_Click({
    try {
      if ([string]::IsNullOrWhiteSpace($tbPrevCmd.Text)) { throw 'No preview command to export.' }
      $sfd = New-Object System.Windows.Forms.SaveFileDialog
      $sfd.Filter = 'Command Script (*.cmd)|*.cmd|All files (*.*)|*.*'
      $sfd.FileName = 'run_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.cmd'
      if ($sfd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $content = "@echo off`r`n" + $tbPrevCmd.Text + "`r`n"
        Set-Content -Path $sfd.FileName -Value $content -Encoding ASCII -Force
      }
    } catch { [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Error','OK','Error') | Out-Null }
  })

  $form.KeyPreview = $true
  $form.Add_KeyDown({ param($s,$e)
    if ($e.KeyCode -eq 'F5') { $btnRegister.PerformClick(); $e.Handled = $true }
    elseif ($e.Control -and $e.KeyCode -eq 'E') { $btnExportCmd.PerformClick(); $e.Handled = $true }
    elseif ($e.Control -and $e.KeyCode -eq 'S') { $btnSaveLog.PerformClick(); $e.Handled = $true }
  })

  $btnCalendar.Add_Click({
    $mode = if ($cmbSchedule.SelectedItem) { [string]$cmbSchedule.SelectedItem } else { 'Once' }
    if ($mode -eq 'Weekly') {
      $dlg = New-Object System.Windows.Forms.Form; $dlg.Text='Pick Days of Week'; $dlg.StartPosition='CenterParent'; $dlg.Size=New-Object System.Drawing.Size(300,260); $dlg.BackColor=$bg; $dlg.ForeColor=$fg
      $mc=New-Object System.Windows.Forms.MonthCalendar; $mc.MaxSelectionCount=31; $mc.Dock='Top'
      $ok=New-Object System.Windows.Forms.Button; $ok.Text='Apply'; $ok.Dock='Bottom'
      $dlg.Controls.Add($mc); $dlg.Controls.Add($ok)
      $ok.Add_Click({ 
        $sel=@{}; $d=$mc.SelectionStart; 
        $dtStart.Value = $d.Date + $dtStart.Value.TimeOfDay; 
        while($d -le $mc.SelectionEnd){ $sel[$d.DayOfWeek.ToString()]=$true; $d=$d.AddDays(1) }; 
        foreach($d in $days){ $weeklyChecks[$d].Checked = $sel.ContainsKey($d) }; 
        $dlg.Close() 
      })
      [void]$dlg.ShowDialog($form)
    } 
    elseif ($mode -eq 'Monthly') {
      $dlg = New-Object System.Windows.Forms.Form; $dlg.Text='Pick Monthly Day'; $dlg.StartPosition='CenterParent'; $dlg.Size=New-Object System.Drawing.Size(300,260); $dlg.BackColor=$bg; $dlg.ForeColor=$fg
      $mc=New-Object System.Windows.Forms.MonthCalendar; $mc.MaxSelectionCount=1; $mc.Dock='Top'
      $ok=New-Object System.Windows.Forms.Button; $ok.Text='Apply'; $ok.Dock='Bottom'
      $dlg.Controls.Add($mc); $dlg.Controls.Add($ok)
      $ok.Add_Click({ 
        $sel=$mc.SelectionStart; 
        $dtStart.Value = $sel.Date + $dtStart.Value.TimeOfDay;
        $cmbDom.SelectedItem=[string]$sel.Day; 
        $cmbNth.SelectedIndex=-1; 
        $cmbDow.SelectedIndex=-1; 
        $dlg.Close() 
      })
      [void]$dlg.ShowDialog($form)
    }
    else {
      [System.Windows.Forms.MessageBox]::Show('Calendar applies to Weekly or Monthly modes.','Info','OK','Information') | Out-Null
    }
  })

  $lblSelectedCompact.Text = '(Selected: ' + [IO.Path]::GetFileName($tbScript.Text) + ')'
  $tbScript.Add_TextChanged({ $lblSelectedCompact.Text = '(Selected: ' + [IO.Path]::GetFileName($tbScript.Text) + ')' })

  Refresh-Preview
  [void]$form.ShowDialog()
}

# Basic SelfTest implementation for stable script compatibility
function Invoke-SelfTest {
  Write-Host "[SELFTEST] Basic validation for stable script..." -ForegroundColor Cyan
  
  # Simple syntax check
  try {
    $tokens = $null; $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($PSCommandPath, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) {
      Write-Host "[SELFTEST] FAIL: Parse errors detected" -ForegroundColor Red
      return $false
    }
    Write-Host "[SELFTEST] PASS: Script syntax valid" -ForegroundColor Green
    return $true
  } catch {
    Write-Host "[SELFTEST] FAIL: $($_.Exception.Message)" -ForegroundColor Red
    return $false
  }
}

try {
  if ($SelfTest) { $success = Invoke-SelfTest; exit $(if($success){0}else{1}) }
  if ($Gui) { Show-Wizard; return }
  if ($PSBoundParameters.Count -eq 0) { Show-Wizard; return }
  if ($Unregister) { Unregister-TaskSafe -TaskName $TaskName; return }
  if (-not $Script) { throw 'Provide -Script for CLI registration.' }
  if (-not (Test-Path -LiteralPath $Script)) { throw ('Script not found: ' + $Script) }
  $staging = Invoke-Staging -UserSelectedScript $Script -TaskName $TaskName -IncludeDirectory:$IncludeDirectory
  $mode = $Schedule; $wDays = $WeeklyDays; $dom = if ($DayOfMonth) { [int]$DayOfMonth } else { 0 }
  if ($dom -eq 0 -and ($WeeksOfMonth -and $NthWeekday)) { $dom = 0 }
  Register-Task -TaskName $TaskName -Description $Description -StagedScript $staging.StagedScript -ArgList $ArgsList -UserContext $UserContext -Highest:$Highest -Schedule $mode -StartAt $StartAt -WeeklyDays $wDays -DayOfMonth $dom -WeeksOfMonth $WeeksOfMonth -NthWeekday $NthWeekday
  if ($TestRun) { Start-TaskNow -TaskName $TaskName }
}
catch { Write-Error $_ }
finally { try { Stop-Transcript | Out-Null } catch {} }
