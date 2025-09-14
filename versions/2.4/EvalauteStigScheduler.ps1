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
  # Top-level mode
  [Parameter(ParameterSetName='GUI')]
  [switch]$Gui,

  # Common CLI controls
  [Parameter(ParameterSetName='CLI')]
  [switch]$Register,
  [Parameter(ParameterSetName='CLI')]
  [switch]$Unregister,
  [Parameter(ParameterSetName='CLI')]
  [switch]$TestRun,

  # Target and args
  [Parameter(ParameterSetName='CLI')]
  [string]$Script,
  [Parameter(ParameterSetName='CLI')]
  [string[]]$ArgsList,
  [Parameter(ParameterSetName='CLI')]
  [switch]$IncludeDirectory,

  # Task identity
  [Parameter(ParameterSetName='CLI')]
  [string]$TaskName = 'Evaluate-STIG Task',
  [Parameter(ParameterSetName='CLI')]
  [string]$Description = 'Runs selected PowerShell script from a staged copy.',

  # Run context
  [Parameter(ParameterSetName='CLI')]
  [ValidateSet('CurrentUser','SYSTEM')]
  [string]$UserContext = 'CurrentUser',
  [Parameter(ParameterSetName='CLI')]
  [switch]$Highest,

  # Schedule selection
  [Parameter(ParameterSetName='CLI')]
  [ValidateSet('Once','Daily','Weekly','Monthly')]
  [string]$Schedule = 'Once',
  [Parameter(ParameterSetName='CLI')]
  [datetime]$StartAt = (Get-Date).AddMinutes(2),
  # Weekly
  [Parameter(ParameterSetName='CLI')]
  [ValidateSet('Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday')]
  [string[]]$WeeklyDays,
  # Monthly options: DayOfMonth OR NthWeekday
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

# --- Paths & logging ---
$ScriptRoot = Split-Path -Parent $PSCommandPath
$LogDir = Join-Path $ScriptRoot 'scripts\wizard_logs'
try { if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null } } catch {}
$ts = (Get-Date).ToUniversalTime().ToString('yyyyMMdd_HHmmss')
$TranscriptPath = Join-Path $LogDir ("wizard-$ts.log")
try { Start-Transcript -Path $TranscriptPath -Force | Out-Null } catch {}

# Staging root for SYSTEM accessibility
$StageRoot = Join-Path $env:ProgramData 'EvaluateStigScheduler'

function Write-Info([string]$msg){ Write-Host $msg -ForegroundColor Cyan }
function Write-Ok([string]$msg){ Write-Host $msg -ForegroundColor Green }
function Write-Warn([string]$msg){ Write-Warning $msg }

# Robust quoting for powershell.exe -File invocation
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
    # If already looks like -Name or named argument with value, keep spacing; else just append
    if ($s -match '^-[A-Za-z_]') {
      $parts += $s
    } else {
      # wrap non-switch strings in single quotes; escape single quotes by doubling
      $parts += ("'" + ($s -replace "'","''") + "'")
    }
  }
  return $parts -join ' '
}

# Stage the selected script (and optionally its directory) into ProgramData under TaskName
function Invoke-Staging {
  param(
    [Parameter(Mandatory)] [string]$UserSelectedScript,
    [Parameter(Mandatory)] [string]$TaskName,
    [switch]$IncludeDirectory
  )
  if (-not (Test-Path -LiteralPath $UserSelectedScript)) { throw ('Script not found: ' + $UserSelectedScript) }
  $taskDirName = ($TaskName -replace '[^A-Za-z0-9._-]','_')
  $StageDir = Join-Path $StageRoot $taskDirName
  if (Test-Path -LiteralPath $StageDir) {
    try { Remove-Item -LiteralPath $StageDir -Recurse -Force -ErrorAction Stop } catch {}
  }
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

# Build Scheduled Task trigger(s)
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
      $daysEnum = @()
      foreach ($d in $WeeklyDays) { $daysEnum += [System.DayOfWeek]::Parse([System.DayOfWeek], $d, $true) }
      return New-ScheduledTaskTrigger -Weekly -DaysOfWeek $daysEnum -At $StartAt
    }
    'Monthly' {
      # Day-of-month variant has precedence when provided
      if ($DayOfMonth -ge 1 -and $DayOfMonth -le 31) {
        return New-ScheduledTaskTrigger -Monthly -DaysOfMonth $DayOfMonth -At $StartAt
      }
      # Support "Last Day" via Day 31 (Task Scheduler interprets invalid days as last valid day)
      if ($DayOfMonth -eq 0 -and $WeeksOfMonth -eq 'Last' -and $NthWeekday -eq 'Day') {
        return New-ScheduledTaskTrigger -Monthly -DaysOfMonth 31 -At $StartAt
      }
      # Nth weekday (WeeksOfMonth + NthWeekday)
      if ($WeeksOfMonth -and $NthWeekday) {
        $weekMap = @{ First=1; Second=2; Third=3; Fourth=4; Last=5 }
        $wom = $weekMap[$WeeksOfMonth]
        if (-not $wom) { throw 'WeeksOfMonth must be First/Second/Third/Fourth/Last' }
        $dow = [System.DayOfWeek]::Parse([System.DayOfWeek], $NthWeekday, $true)
        return New-ScheduledTaskTrigger -Monthly -WeeksOfMonth $wom -DaysOfWeek $dow -At $StartAt
      }
      throw 'Monthly schedule requires -DayOfMonth or -WeeksOfMonth + -NthWeekday.'
    }
    Default { return New-ScheduledTaskTrigger -Once -At $StartAt }
  }
}

# Register/Unregister/TestRun helpers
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
    $taskCmd = 'powershell.exe ' + $argString
    if ($taskCmd.Length -le 240) { $useSchtasks = $true }
  }

  if ($useSchtasks) {
    Write-Info 'Attempting schtasks registration (simple & short command)...'
    $sc = 'ONCE'
    if ($Schedule -eq 'Daily') { $sc = 'DAILY' }
    elseif ($Schedule -eq 'Weekly') { $sc = 'WEEKLY' }
    $st = $StartAt.ToString('HH:mm')
    $baseArgs = @('/Create','/TN',"$TaskName",'/SC',"$sc",'/ST',"$st",'/TR',"$taskCmd",'/F')
    if ($sc -eq 'ONCE') { $baseArgs += @('/SD', $StartAt.ToString('MM/dd/yyyy')) }
    if ($Schedule -eq 'Weekly' -and $WeeklyDays) {
      $abbr = @()
      foreach ($d in $WeeklyDays) { $abbr += ($d.Substring(0,3).ToUpper()) }
      if ($abbr.Count -gt 0) { $baseArgs += @('/D', ($abbr -join ',')) }
    }
    if ($UserContext -eq 'SYSTEM') { $baseArgs += @('/RU','SYSTEM') } else { $baseArgs += @('/RU',"$env:USERDOMAIN\$env:USERNAME",'/IT') }
    if ($Highest) { $baseArgs += @('/RL','HIGHEST') }
    try {
      & schtasks @baseArgs | Out-Null
      if ($LASTEXITCODE -eq 0) {
        Write-Ok ('Task registered via schtasks: ' + $TaskName)
        return
      } else {
        Write-Warn ('schtasks exit code ' + $LASTEXITCODE + '; falling back to API')
      }
    } catch {
      Write-Warn ('schtasks failed: ' + $_.Exception.Message + '; falling back to API')
    }
  }

  # API path (preferred for complex/long commands or Monthly)
  $principal = $null
  if ($UserContext -eq 'SYSTEM') {
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount
  } else {
    $principal = New-ScheduledTaskPrincipal -UserId ("$env:USERDOMAIN\$env:USERNAME") -LogonType Interactive
  }
  if ($Highest) { $principal.RunLevel = 'Highest' }
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
  Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description $Description -Force | Out-Null
  Write-Ok ('Task registered via ScheduledTasks API: ' + $TaskName)
}

function Unregister-TaskSafe {
  param([Parameter(Mandatory)][string]$TaskName)
  $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  if ($t) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false; Write-Ok ('Unregistered task: ' + $TaskName) }
  else { Write-Info ('Task not found: ' + $TaskName) }
}

function Start-TaskNow {
  param([Parameter(Mandatory)][string]$TaskName)
  Start-ScheduledTask -TaskName $TaskName
  Write-Ok "Triggered task '$TaskName' to run now."
}

# ---------------- GUI (Wizard) ----------------
function Show-Wizard {
  Add-Type -AssemblyName System.Windows.Forms
  Add-Type -AssemblyName System.Drawing
  [System.Windows.Forms.Application]::EnableVisualStyles()

  # Colors & fonts
  $bg = [System.Drawing.ColorTranslator]::FromHtml('#12141C')
  $fg = [System.Drawing.ColorTranslator]::FromHtml('#5DADE2')
  $panelBg = [System.Drawing.ColorTranslator]::FromHtml('#1A1F2B')
  $accent = [System.Drawing.ColorTranslator]::FromHtml('#00BFFF')
  $font = New-Object System.Drawing.Font('Segoe UI', 10)
  $mono = New-Object System.Drawing.Font('Consolas', 10)

  $form = New-Object System.Windows.Forms.Form
  $form.Text = 'Evaluate-STIG - Wizard and Scheduler (v2.4)'
  $form.BackColor = $bg
  $form.ForeColor = $fg
  $form.Font = $font
  $form.StartPosition = 'CenterScreen'
  $form.Size = New-Object System.Drawing.Size(1120, 780)
  $form.MinimumSize = New-Object System.Drawing.Size(960, 640)

  $table = New-Object System.Windows.Forms.TableLayoutPanel
  $table.Dock = 'Fill'; $table.RowCount = 2; $table.ColumnCount = 1
  $table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent',100)))
  $form.Controls.Add($table)

  $header = New-Object System.Windows.Forms.Panel
  $header.Dock = 'Top'; $header.Height = 56; $header.BackColor = $panelBg
  $table.Controls.Add($header,0,0)

  $lbl = New-Object System.Windows.Forms.Label
  $lbl.Text = 'Evaluate-STIG Scheduler'; $lbl.AutoSize = $true
  $lbl.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 12)
  $lbl.ForeColor = $accent; $lbl.Location = New-Object System.Drawing.Point(12,12)
  $header.Controls.Add($lbl)

  $tabs = New-Object System.Windows.Forms.TabControl
  $tabs.Dock = 'Fill'
  $table.Controls.Add($tabs,0,1)

  $tabWelcome = New-Object System.Windows.Forms.TabPage
  $tabWelcome.Text = 'Welcome'
  $tabWelcome.BackColor = $bg; $tabWelcome.ForeColor = $fg
  $tabs.TabPages.Add($tabWelcome)

  $tabConfig = New-Object System.Windows.Forms.TabPage
  $tabConfig.Text = 'Configure'
  $tabConfig.BackColor = $bg; $tabConfig.ForeColor = $fg
  $tabs.TabPages.Add($tabConfig)

  $tabReview = New-Object System.Windows.Forms.TabPage
  $tabReview.Text = 'Review'
  $tabReview.BackColor = $bg; $tabReview.ForeColor = $fg
  $tabs.TabPages.Add($tabReview)

  # Welcome
  $wPanel = New-Object System.Windows.Forms.TableLayoutPanel
  $wPanel.Dock = 'Fill'; $wPanel.AutoScroll = $true
  $wPanel.Padding = New-Object System.Windows.Forms.Padding(10)
  $wPanel.ColumnCount = 3; $wPanel.RowCount = 7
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

  $lblScript = New-Object System.Windows.Forms.Label
  $lblScript.Text = 'Target Script (.ps1)'; $lblScript.AutoSize=$true; $lblScript.Anchor='Left'
  $wPanel.Controls.Add($lblScript,0,0)
  $tbScript = New-Object System.Windows.Forms.TextBox
  $tbScript.Anchor='Left,Right'; $tbScript.BackColor=$panelBg; $tbScript.ForeColor=$fg
  $wPanel.Controls.Add($tbScript,1,0)
  $btnBrowse = New-Object System.Windows.Forms.Button
  $btnBrowse.Text='Browse...'; $btnBrowse.FlatStyle='Flat'; $btnBrowse.ForeColor=$fg
  $wPanel.Controls.Add($btnBrowse,2,0)

  $cbIncludeDir = New-Object System.Windows.Forms.CheckBox
  $cbIncludeDir.Text = 'Include entire script directory (recursive)'; $cbIncludeDir.AutoSize=$true
  $wPanel.Controls.Add($cbIncludeDir,1,1)

  $lblArgs = New-Object System.Windows.Forms.Label
  $lblArgs.Text = 'Arguments (auto-generated):'; $lblArgs.AutoSize=$true
  $wPanel.Controls.Add($lblArgs,0,2)
  $panelArgs = New-Object System.Windows.Forms.Panel
  $panelArgs.Dock='Fill'; $panelArgs.AutoScroll=$true; $panelArgs.BackColor=$panelBg; $panelArgs.Padding=New-Object System.Windows.Forms.Padding(6)
  $wPanel.Controls.Add($panelArgs,1,2)
  $wPanel.SetColumnSpan($panelArgs,2)

  # Extra CLI args (freeform)
  $lblExtra = New-Object System.Windows.Forms.Label
  $lblExtra.Text = 'Additional CLI arguments (optional)'; $lblExtra.AutoSize=$true
  $wPanel.Controls.Add($lblExtra,0,3)
  $tbExtra = New-Object System.Windows.Forms.TextBox
  $tbExtra.Dock='Top'; $tbExtra.Multiline=$true; $tbExtra.Height=48; $tbExtra.BackColor=$panelBg; $tbExtra.ForeColor=$fg
  $wPanel.Controls.Add($tbExtra,1,3)
  $wPanel.SetColumnSpan($tbExtra,2)

  $lblPreview = New-Object System.Windows.Forms.Label
  $lblPreview.Text = 'Preview Command:'; $lblPreview.AutoSize=$true
  $wPanel.Controls.Add($lblPreview,0,4)
  $tbPreview = New-Object System.Windows.Forms.TextBox
  $tbPreview.Dock='Top'; $tbPreview.ReadOnly=$true; $tbPreview.BackColor=$panelBg; $tbPreview.ForeColor=$fg
  $wPanel.Controls.Add($tbPreview,1,4)
  $wPanel.SetColumnSpan($tbPreview,2)

  # Welcome navigation (buttons) — right aligned
  $btnNext = New-Object System.Windows.Forms.Button
  $btnNext.Text='Next >'; $btnNext.FlatStyle='Flat'; $btnNext.ForeColor=$fg
  $btnNext.Margin = New-Object System.Windows.Forms.Padding(6)
  $btnNext.Width = 100
  $btnNext.Height = 28
  $navWelcome = New-Object System.Windows.Forms.FlowLayoutPanel
  $navWelcome.FlowDirection = 'RightToLeft'
  $navWelcome.Dock = 'Top'
  $navWelcome.AutoSize = $true
  $navWelcome.Padding = New-Object System.Windows.Forms.Padding(0,6,0,0)
  $navWelcome.Controls.Add($btnNext)
  $wPanel.Controls.Add($navWelcome,0,6)
  $wPanel.SetColumnSpan($navWelcome,3)

  # Configure
  $cPanel = New-Object System.Windows.Forms.TableLayoutPanel
  $cPanel.Dock='Fill'; $cPanel.AutoScroll=$true
  $cPanel.Padding = New-Object System.Windows.Forms.Padding(12)
  $cPanel.ColumnCount=3
  $cPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent',24)))
  $cPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent',56)))
  $cPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent',20)))
  $tabConfig.Controls.Add($cPanel)

  $lblTask = New-Object System.Windows.Forms.Label; $lblTask.Text='Task Name'; $lblTask.AutoSize=$true; $lblTask.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $tbTask = New-Object System.Windows.Forms.TextBox; $tbTask.BackColor=$panelBg; $tbTask.ForeColor=$fg; $tbTask.Width=420; $tbTask.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $cPanel.Controls.Add($lblTask,0,0); $cPanel.Controls.Add($tbTask,1,0)

  $lblDesc = New-Object System.Windows.Forms.Label; $lblDesc.Text='Description'; $lblDesc.AutoSize=$true; $lblDesc.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $tbDesc = New-Object System.Windows.Forms.TextBox; $tbDesc.Multiline=$true; $tbDesc.Height=60; $tbDesc.Width=420; $tbDesc.BackColor=$panelBg; $tbDesc.ForeColor=$fg; $tbDesc.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $cPanel.Controls.Add($lblDesc,0,1); $cPanel.Controls.Add($tbDesc,1,1)

  $lblSel = New-Object System.Windows.Forms.Label; $lblSel.Text='Selected Script'; $lblSel.AutoSize=$true; $lblSel.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $tbSelected = New-Object System.Windows.Forms.TextBox; $tbSelected.ReadOnly=$true; $tbSelected.BackColor=$panelBg; $tbSelected.ForeColor=$fg; $tbSelected.Width=520; $tbSelected.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8); $tbSelected.Anchor='Top,Left,Right'
  $lnkChange = New-Object System.Windows.Forms.LinkLabel; $lnkChange.Text='Change...'; $lnkChange.LinkColor=$accent; $lnkChange.TextAlign='MiddleRight'; $lnkChange.Anchor='Top,Right'
  $cPanel.Controls.Add($lblSel,0,2); $cPanel.Controls.Add($tbSelected,1,2); $cPanel.Controls.Add($lnkChange,2,2)

  $lblSchedule = New-Object System.Windows.Forms.Label; $lblSchedule.Text='Schedule Mode'; $lblSchedule.AutoSize=$true; $lblSchedule.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $cmbSchedule = New-Object System.Windows.Forms.ComboBox; $cmbSchedule.DropDownStyle='DropDownList'; $cmbSchedule.Width=180; $cmbSchedule.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8); $null=$cmbSchedule.Items.AddRange(@('Once','Daily','Weekly','Monthly'))
  $cPanel.Controls.Add($lblSchedule,0,3); $cPanel.Controls.Add($cmbSchedule,1,3)

  $lblWeekly = New-Object System.Windows.Forms.Label; $lblWeekly.Text='Weekly Days'; $lblWeekly.AutoSize=$true; $lblWeekly.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $pWeekly = New-Object System.Windows.Forms.FlowLayoutPanel; $pWeekly.FlowDirection='LeftToRight'; $pWeekly.WrapContents=$true; $pWeekly.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $days = 'Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday'
  $weeklyChecks = @{}
  foreach($d in $days){ $cb=New-Object System.Windows.Forms.CheckBox; $cb.Text=$d; $pWeekly.Controls.Add($cb); $weeklyChecks[$d] = $cb }
  $cPanel.Controls.Add($lblWeekly,0,4); $cPanel.Controls.Add($pWeekly,1,4)

  $lblMonthly = New-Object System.Windows.Forms.Label; $lblMonthly.Text='Monthly Options'; $lblMonthly.AutoSize=$true; $lblMonthly.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $pMonthly = New-Object System.Windows.Forms.FlowLayoutPanel; $pMonthly.FlowDirection='TopDown'; $pMonthly.WrapContents=$false; $pMonthly.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)

  $rowDom = New-Object System.Windows.Forms.FlowLayoutPanel; $rowDom.FlowDirection='LeftToRight'
  $cmbDom = New-Object System.Windows.Forms.ComboBox; $cmbDom.DropDownStyle='DropDownList'; $cmbDom.Width=160
  1..31 | ForEach-Object { [void]$cmbDom.Items.Add([string]$_) }; [void]$cmbDom.Items.Add('Last Day')
  $rowDom.Controls.Add((New-Object System.Windows.Forms.Label -Property @{Text='Day of month:'}))
  $rowDom.Controls.Add($cmbDom)

  $rowNth = New-Object System.Windows.Forms.FlowLayoutPanel; $rowNth.FlowDirection='LeftToRight'
  $cmbNth = New-Object System.Windows.Forms.ComboBox; $cmbNth.DropDownStyle='DropDownList'; $cmbNth.Width=140; $null=$cmbNth.Items.AddRange(@('First','Second','Third','Fourth','Last'))
  $cmbDow = New-Object System.Windows.Forms.ComboBox; $cmbDow.DropDownStyle='DropDownList'; $cmbDow.Width=160; $null=$cmbDow.Items.AddRange($days)
  $rowNth.Controls.Add((New-Object System.Windows.Forms.Label -Property @{Text='Nth weekday:'}))
  $rowNth.Controls.Add($cmbNth); $rowNth.Controls.Add($cmbDow)

  $pMonthly.Controls.Add($rowDom); $pMonthly.Controls.Add($rowNth)
  $cPanel.Controls.Add($lblMonthly,0,5); $cPanel.Controls.Add($pMonthly,1,5)

  $lblStart = New-Object System.Windows.Forms.Label; $lblStart.Text='Start Date/Time'; $lblStart.AutoSize=$true; $lblStart.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $dtStart = New-Object System.Windows.Forms.DateTimePicker; $dtStart.Format='Custom'; $dtStart.CustomFormat='yyyy-MM-dd HH:mm:ss'; $dtStart.ShowUpDown=$true; $dtStart.Width=220; $dtStart.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $cPanel.Controls.Add($lblStart,0,6); $cPanel.Controls.Add($dtStart,1,6)

  $lblRunAs = New-Object System.Windows.Forms.Label; $lblRunAs.Text='Run As'; $lblRunAs.AutoSize=$true; $lblRunAs.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $cmbRunAs = New-Object System.Windows.Forms.ComboBox; $cmbRunAs.DropDownStyle='DropDownList'; $cmbRunAs.Width=180; $cmbRunAs.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8); $null=$cmbRunAs.Items.AddRange(@('Current User','SYSTEM'))
  $cPanel.Controls.Add($lblRunAs,0,7); $cPanel.Controls.Add($cmbRunAs,1,7)

  $cbHighest = New-Object System.Windows.Forms.CheckBox; $cbHighest.Text='Run with highest privileges'; $cbHighest.AutoSize=$true; $cbHighest.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $cPanel.Controls.Add((New-Object System.Windows.Forms.Label),0,8); $cPanel.Controls.Add($cbHighest,1,8)

  # Review
  $rPanel = New-Object System.Windows.Forms.TableLayoutPanel
  $rPanel.Dock='Fill'; $rPanel.AutoScroll=$true; $rPanel.ColumnCount=2; $rPanel.Padding=New-Object System.Windows.Forms.Padding(10)
  $rPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent',25)))
  $rPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent',75)))
  $tabReview.Controls.Add($rPanel)

  $lblPrevCmd = New-Object System.Windows.Forms.Label; $lblPrevCmd.Text='Preview Command'; $lblPrevCmd.AutoSize=$true
  $tbPrevCmd = New-Object System.Windows.Forms.TextBox; $tbPrevCmd.Multiline=$true; $tbPrevCmd.Height=100; $tbPrevCmd.ReadOnly=$true; $tbPrevCmd.BackColor=$panelBg; $tbPrevCmd.ForeColor=$fg; $tbPrevCmd.Font=$mono; $tbPrevCmd.Anchor='Top,Left,Right'; $tbPrevCmd.WordWrap=$false; $tbPrevCmd.ScrollBars='Both'
  $rPanel.Controls.Add($lblPrevCmd,0,0); $rPanel.Controls.Add($tbPrevCmd,1,0)

  $lblPrevTrig = New-Object System.Windows.Forms.Label; $lblPrevTrig.Text='Trigger Details'; $lblPrevTrig.AutoSize=$true
  $tbPrevTrig = New-Object System.Windows.Forms.TextBox; $tbPrevTrig.Multiline=$true; $tbPrevTrig.Height=60; $tbPrevTrig.ReadOnly=$true; $tbPrevTrig.BackColor=$panelBg; $tbPrevTrig.ForeColor=$fg; $tbPrevTrig.Anchor='Top,Left,Right'
  $rPanel.Controls.Add($lblPrevTrig,0,1); $rPanel.Controls.Add($tbPrevTrig,1,1)

  $btnRegister = New-Object System.Windows.Forms.Button; $btnRegister.Text='Register Task'; $btnRegister.FlatStyle='Flat'; $btnRegister.ForeColor=$fg
  $btnUnregister = New-Object System.Windows.Forms.Button; $btnUnregister.Text='Unregister Task'; $btnUnregister.FlatStyle='Flat'; $btnUnregister.ForeColor=$fg
  $btnTest = New-Object System.Windows.Forms.Button; $btnTest.Text='Test Run Now'; $btnTest.FlatStyle='Flat'; $btnTest.ForeColor=$fg
  $btnSaveLog = New-Object System.Windows.Forms.Button; $btnSaveLog.Text='Save Log'; $btnSaveLog.FlatStyle='Flat'; $btnSaveLog.ForeColor=$fg

  $rButtons = New-Object System.Windows.Forms.FlowLayoutPanel
  $rButtons.FlowDirection='RightToLeft'
  $rButtons.AutoSize = $true
  $rButtons.Padding = New-Object System.Windows.Forms.Padding(0,6,0,0)
  $rButtons.Margin = New-Object System.Windows.Forms.Padding(0,6,0,0)
  $rButtons.Anchor = 'Bottom,Right'
  foreach($b in @($btnSaveLog,$btnTest,$btnUnregister,$btnRegister)) { $b.Margin = New-Object System.Windows.Forms.Padding(6); $rButtons.Controls.Add($b) }
  $rPanel.Controls.Add((New-Object System.Windows.Forms.Label),0,2); $rPanel.Controls.Add($rButtons,1,2)

  # AST param parsing using System.Management.Automation.Language.Parser
  function Strip-Quotes {
    param([string]$s)
    if ($null -eq $s) { return $null }
    $t = [string]$s
    if (($t.Length -ge 2) -and (
        (($t.StartsWith('"')) -and ($t.EndsWith('"'))) -or 
        (($t.StartsWith("'")) -and ($t.EndsWith("'"))))) {
      return $t.Substring(1, $t.Length-2)
    }
    return $t
  }
  function Parse-ParamsFromScriptAst {
    param([string]$Path)
    try {
      $tokens=$null; $errors=$null
      $ast=[System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
      if ($errors -and $errors.Count -gt 0) { Write-Warn ("Parse errors: " + ($errors | ForEach-Object { $_.Message } -join '; ')) }
      $pb = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.ParamBlockAst] }, $true)
      if (-not $pb) { return @() }
      $result = @()
      foreach ($p in $pb.Parameters) {
        $name = $p.Name.VariablePath.UserPath
        $typeName = if ($p.StaticType) { $p.StaticType.FullName } else { '' }
        $validateSet = @()
        foreach ($a in $p.Attributes) {
          if ($a.TypeName -and $a.TypeName.FullName -eq 'ValidateSet') {
            foreach ($pos in $a.PositionalArguments) { $validateSet += (Strip-Quotes -s ([string]$pos.Extent.Text)) }
          }
        }
        $default = $null
        if ($p.DefaultValue) { $default = $p.DefaultValue.Extent.Text }
        $result += [pscustomobject]@{ Name=$name; TypeName=$typeName; ValidateSet=$validateSet; Default=$default }
      }
      return $result
    } catch { throw "Failed to parse AST: $($_.Exception.Message)" }
  }

  $paramControls = @{}
  function Build-ArgsUI { param([System.Collections.IEnumerable]$Params)
    $panelArgs.Controls.Clear(); $paramControls=@{}
    $y=10
    foreach ($p in $Params) {
      $lbl = New-Object System.Windows.Forms.Label; $lbl.Text=$p.Name; $lbl.Location=New-Object System.Drawing.Point(8,$y); $lbl.AutoSize=$true; $lbl.ForeColor=$fg
      $panelArgs.Controls.Add($lbl); $y+=20
      $ctrl=$null
      if ($p.ValidateSet -and $p.ValidateSet.Count -gt 0) {
        $ctrl = New-Object System.Windows.Forms.ComboBox; $ctrl.DropDownStyle='DropDownList'; $ctrl.Width=520; $ctrl.Margin=New-Object System.Windows.Forms.Padding(0,0,0,6); $null=$ctrl.Items.AddRange([object[]]$p.ValidateSet)
        if ($p.Default) { $def = Strip-Quotes -s $p.Default; $i=$ctrl.Items.IndexOf($def); if($i -ge 0){ $ctrl.SelectedIndex=$i } }
      } elseif ($p.TypeName -match 'SwitchParameter|Boolean') {
        $ctrl = New-Object System.Windows.Forms.CheckBox; $ctrl.Text='Enable'; $ctrl.Margin=New-Object System.Windows.Forms.Padding(0,0,0,6); if ($p.Default -match 'true') { $ctrl.Checked=$true }
      } elseif ($p.TypeName -match 'Int32|Int64') {
        $ctrl = New-Object System.Windows.Forms.NumericUpDown; $ctrl.Maximum=1000000; $ctrl.Width=160; $ctrl.Margin=New-Object System.Windows.Forms.Padding(0,0,0,6); try { if ($p.Default) { $ctrl.Value = [decimal][int]$p.Default } } catch {}
      } else {
        $ctrl = New-Object System.Windows.Forms.TextBox; $ctrl.Width=520; $ctrl.Margin=New-Object System.Windows.Forms.Padding(0,0,0,6); if ($p.Default) { $ctrl.Text = Strip-Quotes -s $p.Default }
      }
      $ctrl.Location=New-Object System.Drawing.Point(8,$y); $panelArgs.Controls.Add($ctrl); $y+=($ctrl.Height+10)
      $paramControls[$p.Name]=$ctrl
    }
  }

  function Build-ArgListFromUI {
    $parts=@()
    foreach($kv in $paramControls.GetEnumerator()){
      $name=$kv.Key; $ctrl=$kv.Value
      if ($ctrl -is [System.Windows.Forms.CheckBox]) {
        if ($ctrl.Checked) { $parts += ('-' + $name) }
      } elseif ($ctrl -is [System.Windows.Forms.ComboBox]) {
        if ($ctrl.SelectedItem) { $parts += ('-' + $name); $parts += ([string]$ctrl.SelectedItem) }
      } elseif ($ctrl -is [System.Windows.Forms.NumericUpDown]) {
        $parts += ('-' + $name); $parts += ([string][int]$ctrl.Value)
      } else {
        $t=[string]$ctrl.Text; if (-not [string]::IsNullOrWhiteSpace($t)) { $parts += ('-' + $name); $parts += $t }
      }
    }
    return ,$parts
  }

  function Refresh-Preview {
    $s = $tbScript.Text
    if (-not [string]::IsNullOrWhiteSpace($s)) {
      $argListPrev = Build-ArgListFromUI
      $tbPreview.Text = 'powershell.exe ' + (New-QuotedArgumentString -ScriptPath $s -ArgList $argListPrev)
      $tbPrevCmd.Text = $tbPreview.Text
    }
    # Trigger text
    $mode = 'Once'
    if ($cmbSchedule.SelectedItem) { $mode = [string]$cmbSchedule.SelectedItem }
    $trig = 'Schedule: ' + $mode + ' at ' + $dtStart.Value.ToString('yyyy-MM-dd HH:mm:ss')
    if ($mode -eq 'Weekly') {
      $sel=@(); foreach($d in $days){ if($weeklyChecks[$d].Checked){ $sel+=$d } }; if($sel.Count -gt 0){ $trig += ' on ' + ($sel -join ', ') }
    } elseif ($mode -eq 'Monthly') {
      if ($cmbDom.SelectedItem) { $trig += ', day-of-month: ' + [string]$cmbDom.SelectedItem }
      elseif ($cmbNth.SelectedItem -and $cmbDow.SelectedItem) { $trig += ', Nth weekday: ' + [string]$cmbNth.SelectedItem + ' ' + [string]$cmbDow.SelectedItem }
    }
    $tbPrevTrig.Text = $trig
  }

  $btnBrowse.Add_Click({
    $ofd = New-Object System.Windows.Forms.OpenFileDialog
    $ofd.Filter = 'PowerShell (*.ps1)|*.ps1|All files (*.*)|*.*'
    if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
      $tbScript.Text = $ofd.FileName
      $tbSelected.Text = $ofd.FileName
      $params = Parse-ParamsFromScriptAst -Path $ofd.FileName
      Build-ArgsUI -Params $params
      Refresh-Preview
    }
  })
  $btnNext.Add_Click({
    $tabs.SelectedTab = $tabConfig
  })
  $lnkChange.Add_Click({
    $tabs.SelectedTab = $tabWelcome
  })

  $tbScript.Add_TextChanged({ Refresh-Preview })
  $cbIncludeDir.Add_CheckedChanged({ Refresh-Preview })
  $cmbSchedule.Add_SelectedIndexChanged({ Refresh-Preview })
  $dtStart.Add_ValueChanged({ Refresh-Preview })
  foreach($d in $days){ $weeklyChecks[$d].Add_CheckedChanged({ Refresh-Preview }) }
  $cmbDom.Add_SelectedIndexChanged({ if($cmbDom.SelectedItem){ $cmbNth.SelectedIndex=-1; $cmbDow.SelectedIndex=-1 }; Refresh-Preview })
  $cmbNth.Add_SelectedIndexChanged({ if($cmbNth.SelectedItem){ $cmbDom.SelectedIndex=-1 }; Refresh-Preview })
  $cmbDow.Add_SelectedIndexChanged({ if($cmbDow.SelectedItem){ $cmbDom.SelectedIndex=-1 }; Refresh-Preview })

  # Defaults
  $tbTask.Text = 'Evaluate-STIG Task'
  $tbDesc.Text = 'Runs selected PowerShell script from a staged copy.'
  $cmbSchedule.SelectedItem = 'Once'
  $dtStart.Value = (Get-Date).AddMinutes(3)
  $cmbRunAs.SelectedItem = 'SYSTEM'

  $btnRegister.Add_Click({
    try {
      if (-not (Test-Path $tbSelected.Text)) { throw 'Select a valid script on Welcome.' }
      $argList = Build-ArgListFromUI
      $staging = Invoke-Staging -UserSelectedScript $tbSelected.Text -TaskName $tbTask.Text -IncludeDirectory:([bool]$cbIncludeDir.Checked)
      $mode = [string]$cmbSchedule.SelectedItem
      $wDays = @(); foreach($d in $days){ if($weeklyChecks[$d].Checked){ $wDays+=$d } }
      $dom = 0; if ($cmbDom.SelectedItem) { if ([string]$cmbDom.SelectedItem -eq 'Last Day') { $dom = 31 } else { $dom = [int]$cmbDom.SelectedItem } }
      $nth = $null; $dow = $null; if ($cmbNth.SelectedItem -and $cmbDow.SelectedItem){ $nth=[string]$cmbNth.SelectedItem; $dow=[string]$cmbDow.SelectedItem }
      $userCtx = if ($cmbRunAs.SelectedItem -and ([string]$cmbRunAs.SelectedItem -eq 'SYSTEM')) { 'SYSTEM' } else { 'CurrentUser' }

      Register-Task -TaskName $tbTask.Text -Description $tbDesc.Text -StagedScript $staging.StagedScript -ArgList $argList -UserContext $userCtx -Highest:([bool]$cbHighest.Checked) -Schedule $mode -StartAt $dtStart.Value -WeeklyDays $wDays -DayOfMonth $dom -WeeksOfMonth $nth -NthWeekday $dow
      [System.Windows.Forms.MessageBox]::Show('Task registered.','Success','OK','Information') | Out-Null
    } catch { [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Error','OK','Error') | Out-Null }
  })

  $btnUnregister.Add_Click({ try { Unregister-TaskSafe -TaskName $tbTask.Text } catch { [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Error','OK','Error') | Out-Null } })
  $btnTest.Add_Click({ try { Start-TaskNow -TaskName $tbTask.Text } catch { [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Error','OK','Error') | Out-Null } })
  $btnSaveLog.Add_Click({ try { $sfd=New-Object System.Windows.Forms.SaveFileDialog; $sfd.Filter='Text (*.txt)|*.txt|All files (*.*)|*.*'; $sfd.FileName = 'wizard_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.txt'; if($sfd.ShowDialog() -eq 'OK'){ Get-Content -Path $TranscriptPath -ErrorAction SilentlyContinue | Out-File -FilePath $sfd.FileName -Force -Encoding UTF8 } } catch {} })

  # Initial refresh
  Refresh-Preview
  [void]$form.ShowDialog()
}

# ---------------- Main Flow ----------------
try {
  if ($Gui -or ($PSBoundParameters.Count -eq 0)) {
    Show-Wizard
    return
  }

  if ($Unregister) {
    Unregister-TaskSafe -TaskName $TaskName
    return
  }

  if (-not $Script) { throw 'Provide -Script for CLI registration.' }
  if (-not (Test-Path -LiteralPath $Script)) { throw ('Script not found: ' + $Script) }

  $staging = Invoke-Staging -UserSelectedScript $Script -TaskName $TaskName -IncludeDirectory:$IncludeDirectory
  $mode = $Schedule
  $wDays = $WeeklyDays
  $dom = if ($DayOfMonth) { [int]$DayOfMonth } else { 0 }
  if ($dom -eq 0 -and ($WeeksOfMonth -and $NthWeekday)) { $dom = 0 } # Nth weekday path

  Register-Task -TaskName $TaskName -Description $Description -StagedScript $staging.StagedScript -ArgList $ArgsList -UserContext $UserContext -Highest:$Highest -Schedule $mode -StartAt $StartAt -WeeklyDays $wDays -DayOfMonth $dom -WeeksOfMonth $WeeksOfMonth -NthWeekday $NthWeekday
  if ($TestRun) { Start-TaskNow -TaskName $TaskName }
}
catch {
  Write-Error $_
}
finally {
  try { Stop-Transcript | Out-Null } catch {}
}
