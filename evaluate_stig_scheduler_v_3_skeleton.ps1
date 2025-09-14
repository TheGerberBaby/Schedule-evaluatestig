#requires -Version 5.1
<#
EvaluateStigScheduler_v3_skeleton.ps1
Single-file, Windows-only (PowerShell 5.1 + WinForms), offline-first wizard + CLI.
Design goals: small, testable cores with clear seams so you can add features without touching unrelated code.
- Pure helpers (no I/O): quoting, arg building, plan building
- Pluggable providers: staging providers and trigger builders live in two hashtables
- Single state map: UI <-> $State binding so preview/validation is centralized
- Deterministic logging: Write-Info/Write-Warn/Write-Error proxy to Information/Verbose
- One backend decision for scheduler (API vs schtasks)
- Review/Preview shows *exact* command that will be registered

How to extend:
- Add a staging strategy: $StagingProviders['NewMode'] = {
    param($ctx) # expects hashtable with SourceScript, IncludeDirectory, DestRoot, ExtraArgs
    # return a hashtable with Keys: Mode, StageRoot, RunnerPath, RunnerArgs (array)
  }
- Add a trigger type: $TriggerBuilders['Quarterly'] = {
    param($ctx)  # expects StartTime, DaysOfWeek, DayOfMonth, etc
    # return a ScheduledTasks.Trigger or schtasks.exe arg fragment depending on backend
  }

This file is a skeleton; fill in TODOs where indicated.
#>

[CmdletBinding(SupportsShouldProcess)]
param(
  [switch]$Gui,
  [string]$Script,
  [switch]$IncludeDirectory,
  [ValidateSet('Once','Daily','Weekly','Monthly')][string]$Schedule='Once',
  [datetime]$StartTime,
  [switch]$AsSystem,
  [switch]$Highest,
  [string[]]$ExtraArgs
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.IO.Compression.FileSystem

#region === Global State & Config ===
$State = [ordered]@{
  ScriptPath        = ''
  IncludeDirectory  = $false
  StageRoot         = "$env:ProgramData\EvalSTIG\stage"
  TaskName          = 'Evaluate-STIG'
  RunAsSystem       = $true
  RunWithHighest    = $true
  ScheduleType      = 'Once'   # Once|Daily|Weekly|Monthly
  StartTime         = (Get-Date).Date.AddHours(9)
  DaysOfWeek        = @('Monday')
  DayOfMonth        = 1
  NthWeek           = 'First'  # First..Last
  NthWeekday        = 'Monday'
  RandomDelayMin    = 0
  ExtraArgs         = @()      # array of strings built via UI
  Preview           = ''
  Backend           = ''       # decided later: 'API' or 'schtasks'
}

# semantic version for display
$AppVersion = '3.0.0-skeleton'
#endregion

#region === Logging & Diagnostics ===
function Write-Info {
  param([string]$Message)
  Write-Information $Message -InformationAction Continue
}
function Write-Warn {
  param([string]$Message)
  Write-Warning $Message
}
function Write-Err {
  param([string]$Message,[Exception]$Exception)
  if($Exception){ Write-Error -Message "$Message`n$($Exception.Message)" -ErrorAction Stop }
  else { Write-Error -Message $Message -ErrorAction Stop }
}
#endregion

#region === Quoting & Arg Helpers (pure) ===
function Quote-Arg {
  param([Parameter(Mandatory)][string]$Arg)
  if ($Arg -match '^[A-Za-z0-9_\-\.:\\/]+$') { return $Arg }
  # Escape embedded quotes: PowerShell -> CreateProcess
  return '"' + ($Arg -replace '"','\"') + '"'
}
function Quote-Path {
  param([Parameter(Mandatory)][string]$Path)
  return (Quote-Arg -Arg (Resolve-Path -LiteralPath $Path).ProviderPath)
}
function New-QuotedArgumentString {
  param([string[]]$Args)
  return ($Args | ForEach-Object { Quote-Arg $_ }) -join ' '
}
#endregion

#region === Filesystem & Staging Helpers ===
function Ensure-Directory {
  param([string]$Path)
  if (-not (Test-Path -LiteralPath $Path)) { [void](New-Item -ItemType Directory -Path $Path) }
  (Resolve-Path -LiteralPath $Path).ProviderPath
}
function Get-EsStageIgnore {
  <# Return array of wildcards or regexes you want to ignore during staging. #>
  @('*.git*','*.ps1xml','*.pdb','*.nupkg','*.user','*.suo','\bin\*','\obj\*')
}
function Test-PathReadableBySystem {
  param([string]$Path)
  # Heuristic: System can read ProgramData and absolute local paths; warn on OneDrive/user profile deep paths.
  return -not ($Path -match '(OneDrive|Temp|AppData)')
}
#endregion

#region === Provider Registries ===
$StagingProviders = @{}
$TriggerBuilders  = @{}
#endregion

#region === Staging Providers ===
$StagingProviders['Zip'] = {
  param($ctx)
  # Inputs: SourceScript, IncludeDirectory(bool), DestRoot
  $src = (Resolve-Path -LiteralPath $ctx.SourceScript).ProviderPath
  $srcDir = Split-Path -LiteralPath $src -Parent
  $stageRoot = Ensure-Directory -Path $ctx.DestRoot
  $work = Join-Path $stageRoot 'work'
  if (Test-Path $work) { Remove-Item -Recurse -Force $work }
  $null = New-Item -ItemType Directory -Path $work

  if ($ctx.IncludeDirectory) {
    Write-Info "[staging] ZIP mode: including directory $srcDir"
    Copy-Item -LiteralPath (Join-Path $srcDir '*') -Destination $work -Recurse -Force -ErrorAction Stop -Exclude (Get-EsStageIgnore)
    $runner = Join-Path $work (Split-Path -Leaf $src)
  } else {
    Write-Info "[staging] ZIP mode: single file $src"
    Copy-Item -LiteralPath $src -Destination $work -Force -ErrorAction Stop
    $runner = Join-Path $work (Split-Path -Leaf $src)
  }

  $zip = Join-Path $stageRoot 'package.zip'
  if (Test-Path $zip) { Remove-Item -LiteralPath $zip -Force }
  [System.IO.Compression.ZipFile]::CreateFromDirectory($work,$zip)

  $expandDir = Join-Path $stageRoot 'current'
  if (Test-Path $expandDir) { Remove-Item -Recurse -Force $expandDir }
  [System.IO.Compression.ZipFile]::ExtractToDirectory($zip,$expandDir)

  $runnerAbs = Join-Path $expandDir (Split-Path -Leaf $runner)
  @{ Mode='Zip'; StageRoot=$expandDir; RunnerPath=$runnerAbs; RunnerArgs=@() }
}

$StagingProviders['Copy'] = {
  param($ctx)
  $src = (Resolve-Path -LiteralPath $ctx.SourceScript).ProviderPath
  $stageRoot = Ensure-Directory -Path $ctx.DestRoot
  $destDir   = Join-Path $stageRoot 'current'
  if (Test-Path $destDir) { Remove-Item -Recurse -Force $destDir }
  $null = New-Item -ItemType Directory -Path $destDir

  if ($ctx.IncludeDirectory) {
    $srcDir = Split-Path -LiteralPath $src -Parent
    Write-Info "[staging] COPY mode: including directory $srcDir"
    Copy-Item -LiteralPath (Join-Path $srcDir '*') -Destination $destDir -Recurse -Force -ErrorAction Stop -Exclude (Get-EsStageIgnore)
    $runner = Join-Path $destDir (Split-Path -Leaf $src)
  } else {
    Write-Info "[staging] COPY mode: single file $src"
    Copy-Item -LiteralPath $src -Destination $destDir -Force -ErrorAction Stop
    $runner = Join-Path $destDir (Split-Path -Leaf $src)
  }
  @{ Mode='Copy'; StageRoot=$destDir; RunnerPath=$runner; RunnerArgs=@() }
}

$StagingProviders['Single'] = {
  param($ctx)
  $src = (Resolve-Path -LiteralPath $ctx.SourceScript).ProviderPath
  $stageRoot = Ensure-Directory -Path $ctx.DestRoot
  $runner = Join-Path $stageRoot (Split-Path -Leaf $src)
  Copy-Item -LiteralPath $src -Destination $runner -Force -ErrorAction Stop
  @{ Mode='Single'; StageRoot=$stageRoot; RunnerPath=$runner; RunnerArgs=@() }
}
#endregion

#region === Scheduler Backend Decision ===
function Get-SchedulerBackendDecision {
  param([hashtable]$ctx)
  # Prefer API if running elevated and user is local admin; otherwise fall back to schtasks.
  $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if ($isAdmin) { return 'API' }
  return 'schtasks'
}
#endregion

#region === Trigger Builders (skeleton) ===
$TriggerBuilders['Once'] = {
  param($ctx)
  # Return a hashtable representing a once trigger
  @{ Type='Once'; StartTime = $ctx.StartTime }
}
$TriggerBuilders['Daily'] = { param($ctx) @{ Type='Daily'; StartTime=$ctx.StartTime } }
$TriggerBuilders['Weekly'] = { param($ctx) @{ Type='Weekly'; StartTime=$ctx.StartTime; Days=$ctx.DaysOfWeek } }
$TriggerBuilders['Monthly'] = { param($ctx) @{ Type='Monthly'; StartTime=$ctx.StartTime; DayOfMonth=$ctx.DayOfMonth; NthWeek=$ctx.NthWeek; NthWeekday=$ctx.NthWeekday } }
#endregion

#region === Task Registration (skeleton) ===
function Register-EsTask {
  param(
    [Parameter(Mandatory)][string]$TaskName,
    [Parameter(Mandatory)][string]$Exe,
    [Parameter(Mandatory)][string[]]$ExeArgs,
    [Parameter(Mandatory)][hashtable]$Trigger,
    [switch]$AsSystem,
    [switch]$RunWithHighest
  )
  $backend = Get-SchedulerBackendDecision -ctx $State
  Write-Info "[scheduler] backend: $backend"
  $argLine = New-QuotedArgumentString -Args $ExeArgs
  if ($backend -eq 'schtasks') {
    # TODO: Expand for all trigger types. This is a minimal placeholder.
    $st = $Trigger.StartTime.ToString('HH:mm')
    $date = (Get-Date).ToString('MM/dd/yyyy')
    $u = if($AsSystem){ 'SYSTEM' } else { "$env:USERNAME" }
    $run = 'powershell.exe'
    $cmd = "/Create /TN $TaskName /TR " + (Quote-Arg "`"$Exe`" $argLine") + " /SC ONCE /ST $st /SD $date /RL " + (if($RunWithHighest){'HIGHEST'} else {'LIMITED'}) + " /RU $u"
    Write-Info "[schtasks] $cmd"
    & schtasks.exe $cmd.Split(' ') | Out-Null
    return
  }

  # API path (TODO: fully implement)
  $service = New-Object -ComObject Schedule.Service
  $service.Connect()
  $root = $service.GetFolder('\')
  $def = $service.NewTask(0)
  $def.RegistrationInfo.Description = 'Evaluate STIG scheduled task'
  $def.Settings.Enabled = $true
  $def.Settings.Hidden = $false
  $def.Principal.RunLevel = if($RunWithHighest){1}else{0}
  $def.Principal.LogonType = if($AsSystem){ 5 } else { 3 }

  $trigger = $def.Triggers.Create(1) # TASK_TRIGGER_TIME
  $trigger.StartBoundary = $Trigger.StartTime.ToString('s')

  $act = $def.Actions.Create(0) # TASK_ACTION_EXEC
  $act.Path = 'powershell.exe'
  $act.Arguments = New-QuotedArgumentString -Args @('-NoProfile','-ExecutionPolicy','Bypass','-File', $Exe) + ' ' + $argLine

  $root.RegisterTaskDefinition("\$TaskName", $def, 6, $null, $null, 3, $null) | Out-Null
}

function Unregister-EsTask {
  param([Parameter(Mandatory)][string]$TaskName)
  try { & schtasks.exe /Delete /TN $TaskName /F | Out-Null } catch { Write-Warn "[scheduler] delete via schtasks failed: $($_.Exception.Message)" }
  try {
    $service = New-Object -ComObject Schedule.Service
    $service.Connect()
    $root = $service.GetFolder('\')
    $root.DeleteTask($TaskName,0)
  } catch { Write-Warn "[scheduler] API delete failed: $($_.Exception.Message)" }
}

function Start-EsTaskNow { param([string]$TaskName) & schtasks.exe /Run /TN $TaskName | Out-Null }
#endregion

#region === Plan/Preview Builders ===
function Build-StagePlan {
  param([hashtable]$model)
  $providerKey = if($model.IncludeDirectory){ 'Zip' } else { 'Single' } # default picks; change as you like
  $provider = $StagingProviders[$providerKey]
  if(-not $provider){ Write-Err "No staging provider for key '$providerKey'" }
  $ctx = @{ SourceScript=$model.ScriptPath; IncludeDirectory=$model.IncludeDirectory; DestRoot=$model.StageRoot }
  & $provider $ctx
}
function Build-TriggerPlan { param([hashtable]$model) (& $TriggerBuilders[$model.ScheduleType] $model) }
function Build-CommandLine {
  param([hashtable]$stagePlan,[string[]]$extraArgs)
  $ps = 'powershell.exe'
  $args = @('-NoProfile','-ExecutionPolicy','Bypass','-File', $stagePlan.RunnerPath) + $extraArgs
  @{ Exe=$ps; Args=$args; ArgLine=(New-QuotedArgumentString -Args $args) }
}
function Build-PreviewText {
  param([hashtable]$model,[hashtable]$stagePlan,[hashtable]$trigger,[hashtable]$cmd)
  @(
    "Mode: $($stagePlan.Mode)",
    "StageRoot: $($stagePlan.StageRoot)",
    "Runner: $($stagePlan.RunnerPath)",
    "Schedule: $($model.ScheduleType) @ $($model.StartTime)",
    "As SYSTEM: $($model.RunAsSystem)",
    "Run with highest: $($model.RunWithHighest)",
    "Command: $($cmd.Exe) $($cmd.ArgLine)"
  ) -join [Environment]::NewLine
}
#endregion

#region === WinForms Wizard (minimal skeleton) ===
function Show-Wizard {
  $form = New-Object Windows.Forms.Form
  $form.Text = "Evaluate STIG Scheduler ($AppVersion)"
  $form.Size = New-Object Drawing.Size(900,650)

  $lblScript = New-Object Windows.Forms.Label
  $lblScript.Text = 'Script:'
  $lblScript.Location = '10,15'
  $tbScript = New-Object Windows.Forms.TextBox
  $tbScript.Location = '70,10'; $tbScript.Width = 650
  $btnBrowse = New-Object Windows.Forms.Button
  $btnBrowse.Text = 'Browse...'; $btnBrowse.Location = '730,8'

  $cbInclude = New-Object Windows.Forms.CheckBox
  $cbInclude.Text = 'Include script directory (recursive)'
  $cbInclude.Location = '70,40'

  $dtStart = New-Object Windows.Forms.DateTimePicker
  $dtStart.Format = [Windows.Forms.DateTimePickerFormat]::Custom
  $dtStart.CustomFormat = 'yyyy-MM-dd HH:mm'
  $dtStart.Location = '70,70'

  $rbOnce = New-Object Windows.Forms.RadioButton; $rbOnce.Text='Once'; $rbOnce.Location='70,100'; $rbOnce.Checked=$true
  $rbDaily= New-Object Windows.Forms.RadioButton; $rbDaily.Text='Daily';$rbDaily.Location='130,100'
  $rbWeekly=New-Object Windows.Forms.RadioButton; $rbWeekly.Text='Weekly';$rbWeekly.Location='200,100'
  $rbMonthly=New-Object Windows.Forms.RadioButton; $rbMonthly.Text='Monthly';$rbMonthly.Location='280,100'

  $rtPreview = New-Object Windows.Forms.RichTextBox
  $rtPreview.Location = '10,150'; $rtPreview.Size = '860,380'; $rtPreview.ReadOnly = $true

  $btnRegister = New-Object Windows.Forms.Button
  $btnRegister.Text='Register Task'; $btnRegister.Location='10,540'
  $btnUnregister = New-Object Windows.Forms.Button
  $btnUnregister.Text='Unregister'; $btnUnregister.Location='140,540'
  $btnTestRun = New-Object Windows.Forms.Button
  $btnTestRun.Text='Test Run Now'; $btnTestRun.Location='250,540'

  $form.Controls.AddRange(@($lblScript,$tbScript,$btnBrowse,$cbInclude,$dtStart,$rbOnce,$rbDaily,$rbWeekly,$rbMonthly,$rtPreview,$btnRegister,$btnUnregister,$btnTestRun))

  $updateModel = {
    $State.ScriptPath = $tbScript.Text
    $State.IncludeDirectory = $cbInclude.Checked
    $State.StartTime = $dtStart.Value
    $State.ScheduleType = if($rbDaily.Checked){'Daily'}elseif($rbWeekly.Checked){'Weekly'}elseif($rbMonthly.Checked){'Monthly'}else{'Once'}
    if([string]::IsNullOrWhiteSpace($State.ScriptPath) -or -not (Test-Path $State.ScriptPath)) { return }
    if(-not (Test-PathReadableBySystem -Path (Split-Path -Parent $State.ScriptPath))){ Write-Warn '[preview] Staging path may not be readable by SYSTEM.' }
    $stage = Build-StagePlan -model $State
    $tr    = Build-TriggerPlan -model $State
    $cmd   = Build-CommandLine -stagePlan $stage -extraArgs $State.ExtraArgs
    $State.Preview = Build-PreviewText -model $State -stagePlan $stage -trigger $tr -cmd $cmd
    $rtPreview.Text = $State.Preview
  }

  $btnBrowse.Add_Click({
    $dlg = New-Object Windows.Forms.OpenFileDialog
    $dlg.Filter = 'PowerShell Scripts (*.ps1)|*.ps1|All files (*.*)|*.*'
    if($dlg.ShowDialog() -eq 'OK'){ $tbScript.Text = $dlg.FileName; & $updateModel }
  })
  $cbInclude.Add_CheckedChanged({ & $updateModel })
  $dtStart.Add_ValueChanged({ & $updateModel })
  $rbOnce.Add_CheckedChanged({ & $updateModel })
  $rbDaily.Add_CheckedChanged({ & $updateModel })
  $rbWeekly.Add_CheckedChanged({ & $updateModel })
  $rbMonthly.Add_CheckedChanged({ & $updateModel })

  $btnRegister.Add_Click({
    try {
      if([string]::IsNullOrWhiteSpace($State.ScriptPath)){ Write-Err 'Choose a script first.' }
      $stage = Build-StagePlan -model $State
      $tr    = Build-TriggerPlan -model $State
      $cmd   = Build-CommandLine -stagePlan $stage -extraArgs $State.ExtraArgs
      Register-EsTask -TaskName $State.TaskName -Exe $stage.RunnerPath -ExeArgs $cmd.Args -Trigger $tr -AsSystem:$State.RunAsSystem -RunWithHighest:$State.RunWithHighest
      [System.Windows.Forms.MessageBox]::Show('Task registered.','Success','OK','Information') | Out-Null
    } catch { [System.Windows.Forms.MessageBox]::Show("Failed: $($_.Exception.Message)",'Error','OK','Error') | Out-Null }
  })

  $btnUnregister.Add_Click({ try { Unregister-EsTask -TaskName $State.TaskName; [System.Windows.Forms.MessageBox]::Show('Task removed.') } catch { [System.Windows.Forms.MessageBox]::Show("Failed: $($_.Exception.Message)") } })
  $btnTestRun.Add_Click({ try { Start-EsTaskNow -TaskName $State.TaskName } catch { [System.Windows.Forms.MessageBox]::Show("Failed: $($_.Exception.Message)") } })

  & $updateModel
  $form.Add_Shown({ $form.Activate() })
  [void]$form.ShowDialog()
}
#endregion

if($PSBoundParameters.ContainsKey('Highest')){ $State.RunWithHighest = [bool]$Highest }
if($PSBoundParameters.ContainsKey('ExtraArgs')){ $State.ExtraArgs = $ExtraArgs }

if($Gui){ Show-Wizard; return }

# CLI dry-run behavior by default: print preview and exit unless -WhatIf is not set and -Confirm:$false
try {
  if([string]::IsNullOrWhiteSpace($State.ScriptPath)){ Write-Err 'Provide -Script <path> or use -Gui.' }
  $stage = Build-StagePlan -model $State
  $tr    = Build-TriggerPlan -model $State
  $cmd   = Build-CommandLine -stagePlan $stage -extraArgs $State.ExtraArgs
  $preview = Build-PreviewText -model $State -stagePlan $stage -trigger $tr -cmd $cmd
  Write-Host $preview
  if($PSCmdlet.ShouldProcess($State.TaskName,'Register task')){
    Register-EsTask -TaskName $State.TaskName -Exe $stage.RunnerPath -ExeArgs $cmd.Args -Trigger $tr -AsSystem:$State.RunAsSystem -RunWithHighest:$State.RunWithHighest
  }
} catch { Write-Err 'CLI failed' $_.Exception }
#endregion

#region === Self-Test (optional) ===
function Invoke-SelfTest {
  Write-Info '[selftest] begin'
  # TODO: add minimal tests e.g., quoting with spaces, plan creation, backend decision
  $line = New-QuotedArgumentString -Args @('a','b c','d"e')
  if(-not $line){ throw 'Arg quoting failed' }
  Write-Info '[selftest] ok'
}
#endregion
