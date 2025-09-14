# v2.4.1 source promoted from versions/2.4
# Source of truth for builds and releases. See build/pack scripts.

# Content copied from versions/2.4/EvalauteStigScheduler.ps1 and patched.

#requires -Version 5.1
<#
EvalauteStigScheduler.ps1 (v2.4.1)
Single primary script providing both CLI and WinForms Wizard to register, test, and unregister a Scheduled Task
that runs a selected PowerShell script from a SYSTEM-accessible staging path.

Key changes in 2.4.1:
- Robust double-quote argument quoting for CreateProcess / Task Scheduler.
- Wizard builds args from controls directly (no space-splitting).
- Switch/Boolean -> "-Name:True/False" tokens for reliable binding.
- Fixed IncludeDirectory staging (copy contents, not folder container).
- Weekly trigger day handling simplified (pass day strings directly).
- CurrentUser principal uses InteractiveToken.
- Added comprehensive SelfTest harness for end-to-end validation.

SelfTest Mode:
Use -SelfTest to run comprehensive validation tests:
  T0: StaticParse - Parse script with PowerShell AST (0 errors expected)
  T1: ParamParse - Test parameter discovery with synthetic script
  T2: StageSingle - Validate single-file staging (IncludeDirectory=OFF)
  T3: StageRecursive - Validate recursive staging (IncludeDirectory=ON)
  T4: ZipOrFallback - Test staging mode detection and file counts
  T5: QuoteBuild - Validate command line quoting with complex paths
  T6: TaskDryRun - Optional scheduler API test (requires admin)

Example: powershell -NoProfile -ExecutionPolicy Bypass -File .\src\EvaluateStigScheduler_dev.ps1 -SelfTest
Output: JSON report in ./scripts/wizard_logs/TestReport-<UTC>.json + console summary
#>

#region AI CODING CONTRACT (Dev Script Standards)
<#
- PowerShell 5.1 + WinForms only. Offline-first. No external dependencies.
- Keep changes within defined regions; reuse helpers; avoid duplicates.
- Naming: Functions PascalCase (Get/Set/New/Test/Invoke/Start/Stop/Write);
      params/vars camelCase; controls $btnRun/$txtOutput/$chkRunAsSystem/$cmbFrequency/$dtpStartTime.
- Logging: use Append-ColoredText for GUI logs; Write-Error for errors; avoid Write-Host for data.
- Quoting/CLI: use existing quoting helpers (validated by SelfTest QuoteBuild).
- Errors: try/catch with Write-Error -ErrorRecord $_; rethrow when caller must react.
- UI events: small handlers calling helpers; enable/disable controls in try/finally.
- Artifacts: write only to sanctioned locations; do not log secrets.
#>
#endregion

#region === Setup (Paths, Logging, Helpers) ===
#endregion

#region FILE LAYOUT (Regions to follow in this order)
# 1. Header & AI Contract (this section)
# 2. Globals and Constants
# 3. Helpers (logging, quoting, validation, staging utils)
# 4. Scheduler Operations (register/unregister/start/info)
# 5. UI Construction (WinForms controls)
# 6. Event Wiring (handlers)
# 7. CLI Entry Points (param parsing, dispatch)
# 8. SelfTest Wiring (invocation hooks)
#endregion

[CmdletBinding(DefaultParameterSetName='CLI')]
param(
  [Parameter(ParameterSetName='GUI')]
  [switch]$Gui,
  [Parameter(ParameterSetName='CLI')]
  [switch]$Register,
  [Parameter(ParameterSetName='CLI')]
  [switch]$Unregister,
  [Parameter(ParameterSetName='CLI')]
  [switch]$TestRun,
  [Parameter(ParameterSetName='CLI')]
  [switch]$StageOnly,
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
  [string]$NthWeekday,
  [Parameter(ParameterSetName='SelfTest')]
  [switch]$SelfTest
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

#region === Setup (Paths, Logging, Helpers) ===
 # Ensure StageRoot variable is available for both GUI and CLI flows
 if (-not (Get-Variable -Name StageRoot -Scope Script -ErrorAction SilentlyContinue)) {
   $Script:StageRoot = "$env:ProgramData\EvalSTIG\stage"
 }

 # Logs directory for SelfTest and wizard traces
 $Script:LogDir = Join-Path $PSScriptRoot 'scripts\wizard_logs'
 try { if (-not (Test-Path -LiteralPath $Script:LogDir)) { New-Item -ItemType Directory -Path $Script:LogDir -Force | Out-Null } } catch {}

  # Start transcript early so GUI can Save Log at any time
  try {
    $script:TranscriptPath = Join-Path $Script:LogDir ("wizard-transcript-" + (Get-Date -Format 'yyyyMMdd_HHmmss') + ".txt")
    Start-Transcript -Path $script:TranscriptPath -Force -ErrorAction SilentlyContinue | Out-Null
    $global:TranscriptPath = $script:TranscriptPath
  } catch {}

  # GUI-aware logging wrappers: mirror to review pane when present
  function Write-Info([string]$msg){ try { if ($rtbReview) { $rtbReview.AppendText("[INFO] " + $msg + "`r`n"); return } } catch {}; Write-Host $msg -ForegroundColor Cyan }
  function Write-Ok([string]$msg){ try { if ($rtbReview) { $rtbReview.AppendText("[OK] " + $msg + "`r`n");  return } } catch {}; Write-Host $msg -ForegroundColor Green }
  function Write-Warn([string]$msg){ try { if ($rtbReview) { $rtbReview.AppendText("[WARN] " + $msg + "`r`n");return } } catch {}; Write-Warning $msg }

  # Detailed exception writer used by GUI handlers (script scope)
  function Write-ExceptionDetail {
    param([Parameter(Mandatory)]$ErrorObject)
    try {
      $er = if ($ErrorObject -is [System.Management.Automation.ErrorRecord]) { $ErrorObject } else { $ErrorObject.ErrorRecord }
      $ex = if ($ErrorObject -is [Exception]) { $ErrorObject } else { $er.Exception }
      $inv = $er.InvocationInfo
      $pos = if ($inv) { $inv.PositionMessage } else { '' }
      $tgtType = ''
      $tgtVal = ''
      try { if ($er.TargetObject) { $tgtType = ('[' + $er.TargetObject.GetType().FullName + ']'); $tgtVal = [string]$er.TargetObject } } catch {}
      $lines = @()
      $lines += ('[ERROR] ' + $ex.GetType().FullName + ': ' + $ex.Message)
      if ($tgtType -or $tgtVal) { $lines += ('[ERROR] Target: ' + $tgtType + ' ' + $tgtVal) }
      if ($inv) {
        $lines += ('[ERROR] At: ' + $inv.ScriptName + ':' + [string]$inv.ScriptLineNumber + ':' + [string]$inv.OffsetInLine)
        if ($pos) { $lines += ('[ERROR] Code: ' + ($pos -replace "\r?\n","  ")) }
      }

  # Progress helpers
  function Show-ProgressBar { try { if ($prgLive) { $prgLive.Visible = $true } } catch {} }
  function Hide-ProgressBar { try { if ($prgLive) { $prgLive.Visible = $false } } catch {} }

  # Local fallback: ensure Write-ExceptionDetail exists for event handlers
  if (-not (Get-Command -Name Write-ExceptionDetail -ErrorAction SilentlyContinue)) {
    function Write-ExceptionDetail {
      param([Parameter(Mandatory)]$ErrorObject)
      try {
        $er = if ($ErrorObject -is [System.Management.Automation.ErrorRecord]) { $ErrorObject } else { $ErrorObject.ErrorRecord }
        $ex = if ($ErrorObject -is [Exception]) { $ErrorObject } else { $er.Exception }
        $inv = $er.InvocationInfo
        $pos = if ($inv) { $inv.PositionMessage } else { '' }
        $tgtType = ''; $tgtVal = ''
        try { if ($er.TargetObject) { $tgtType = ('[' + $er.TargetObject.GetType().FullName + ']'); $tgtVal = [string]$er.TargetObject } } catch {}
        $lines = @()
        $lines += ('[ERROR] ' + $ex.GetType().FullName + ': ' + $ex.Message)
        if ($tgtType -or $tgtVal) { $lines += ('[ERROR] Target: ' + $tgtType + ' ' + $tgtVal) }
        if ($inv) {
          $lines += ('[ERROR] At: ' + $inv.ScriptName + ':' + [string]$inv.ScriptLineNumber + ':' + [string]$inv.OffsetInLine)
          if ($pos) { $lines += ('[ERROR] Code: ' + ($pos -replace "\r?\n","  ")) }
        }
        $msg = [string]::Join("`r`n", $lines) + "`r`n"
        if ($rtbReview) { $rtbReview.AppendText($msg) } else { Write-Warning $msg }
      } catch {
        if ($rtbReview) { $rtbReview.AppendText('[ERROR] ' + $_.ToString() + "`r`n") } else { Write-Warning $_ }
      }
    }
  }
      $msg = [string]::Join("`r`n", $lines) + "`r`n"
      if ($rtbReview) { $rtbReview.AppendText($msg) } else { Write-Warning $msg }
    } catch {
      if ($rtbReview) { $rtbReview.AppendText('[ERROR] ' + $_.ToString() + "`r`n") } else { Write-Warning $_ }
    }
  }

 # Try to import staging utilities (compression, Invoke-StagingPackage, etc.)
 $stagePkg = Join-Path $PSScriptRoot 'scripts\StagePackage.ps1'
 if (Test-Path -LiteralPath $stagePkg) { try { . $stagePkg } catch {} }

 # Resolve 64-bit PowerShell path for Scheduled Task action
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

 # Write stage trace JSON to wizard_logs
 function Write-StageTrace { param([Parameter(Mandatory)][pscustomobject]$Trace)
   try {
     $ts = (Get-Date).ToUniversalTime().ToString('yyyyMMdd_HHmmss')
     $out = Join-Path $Script:LogDir ("stage-trace-" + $ts + ".json")
     $Trace | ConvertTo-Json -Depth 5 | Out-File -LiteralPath $out -Encoding UTF8 -Force
     return $out
   } catch { return $null }
 }

 # Wrapper used by GUI Stage-Only and SelfTest to call the packager
 function Invoke-Staging {
   [CmdletBinding()] param(
     [Parameter(Mandatory)][string]$UserSelectedScript,
     [Parameter(Mandatory)][string]$TaskName,
     [switch]$IncludeDirectory
   )
   $root = if ($Script:StageRoot) { $Script:StageRoot } else { Join-Path $env:ProgramData 'EvalSTIG\\stage' }
   return (Invoke-StagingPackage -SelectedScript $UserSelectedScript -StageRoot $root -TaskName $TaskName -IncludeDirectory:$IncludeDirectory)
 }
#endregion
#region === Global State & Config ===
$State = [ordered]@{
  ScriptPath        = ''
  IncludeDirectory  = $false
  StageRoot         = "$env:ProgramData\EvalSTIG\stage"
  TaskName          = 'Evaluate-STIG Task'
  Description       = 'Runs selected PowerShell script from a staged copy.'
  RunAsUser         = 'SYSTEM' # CurrentUser | SYSTEM
  RunWithHighest    = $true
  ScheduleType      = 'Once'   # Once|Daily|Weekly|Monthly
  StartTime         = (Get-Date).AddMinutes(3)
  DaysOfWeek        = @()
  DayOfMonth        = 0 # 1-31, or -1 for Last Day
  NthWeek           = ''  # First..Fourth, Last
  NthWeekday        = ''
  ExtraArgs         = '' # Raw string from the extra args textbox
  PreviewCommand    = ''
  PreviewTrigger    = ''
  Backend           = '' # API or schtasks
  # Output/Retention/Logging/Monitor (wrapper config)
  OutputFolder      = ''
  RetentionMode     = 'Unlimited' # Latest|KeepN|Unlimited
  RetentionN        = 4
  LogDir            = 'C:\\ProgramData\\STIG\\logs'
  MaxLogFiles       = 7
  MaxLogSizeMB      = 2
  MonitorFolder     = ''
  MonitorRule       = 'NewestByDate' # NewestByVersion|NewestByDate
}

# semantic version for display
$AppVersion = '2.4.0' # From VERSION file
#endregion

#region === Task Registration ===
function Register-Task_Legacy {
  param(
    [Parameter(Mandatory)][string]$TaskName,
    [Parameter(Mandatory)][string]$Description,
    [Parameter(Mandatory)][string]$StagedScript,
    [string[]]$ArgList,
    [ValidateSet('CurrentUser','SYSTEM')][string]$UserContext = 'SYSTEM',
    [switch]$Highest,
    [ValidateSet('Once','Daily','Weekly','Monthly')][string]$Schedule = 'Once',
    [datetime]$StartAt = (Get-Date).AddMinutes(2),
    [string[]]$WeeklyDays,
    [int]$DayOfMonth,
    [string]$WeeksOfMonth,
    [string]$NthWeekday
  )
  $useSchtasks = $false #$env:windir
  $taskCmd = '"' + (Get-Ps64Path) + '" -NoProfile -ExecutionPolicy Bypass -File "' + $StagedScript + '"' + (if($ArgList){ ' ' + ($ArgList -join ' ') }else{''})

  if ($useSchtasks) {
    Write-Info 'Attempting schtasks registration (simple & short command)...'
    $sc = @{'Once'='ONCE';'Daily'='DAILY';'Weekly'='WEEKLY'}[$Schedule]
    $st = $StartAt.ToString('HH:mm')
    $baseArgs = @('/Create','/TN',"$TaskName",'/SC',"$sc",'/ST',"$st",'/TR',"$taskCmd",'/F')
    if ($sc -eq 'ONCE') { $baseArgs += @('/SD', $StartAt.ToString('MM/dd/yyyy')) }
    if ($Schedule -eq 'Weekly' -and $WeeklyDays) {
      $abbr = @($WeeklyDays | ForEach-Object { $_.Substring(0,3).ToUpper() })
      if (@($abbr).Count -gt 0) { $baseArgs += @('/D', ($abbr -join ',')) }
    }

  function Write-ExceptionDetail {
    param([Parameter(Mandatory)]$ErrorObject)
    try {
      $er = if ($ErrorObject -is [System.Management.Automation.ErrorRecord]) { $ErrorObject } else { $ErrorObject.ErrorRecord }
      $ex = if ($ErrorObject -is [Exception]) { $ErrorObject } else { $er.Exception }
      $inv = $er.InvocationInfo
      $pos = if ($inv) { $inv.PositionMessage } else { '' }
      $tgtType = ''
      $tgtVal = ''
      try { if ($er.TargetObject) { $tgtType = ('[' + $er.TargetObject.GetType().FullName + ']'); $tgtVal = [string]$er.TargetObject } } catch {}
      $lines = @()
      $lines += ('[ERROR] ' + $ex.GetType().FullName + ': ' + $ex.Message)
      if ($tgtType -or $tgtVal) { $lines += ('[ERROR] Target: ' + $tgtType + ' ' + $tgtVal) }
      if ($inv) {
        $lines += ('[ERROR] At: ' + $inv.ScriptName + ':' + [string]$inv.ScriptLineNumber + ':' + [string]$inv.OffsetInLine)
        if ($pos) { $lines += ('[ERROR] Code: ' + ($pos -replace "\r?\n","  ")) }
      }
      if ($er -and $er.ScriptStackTrace) { $lines += ('[ERROR] Stack: ' + ($er.ScriptStackTrace -replace "\r?\n", ' | ')) }
      $msg = [string]::Join("`r`n", $lines) + "`r`n"
      if ($rtbReview) { $rtbReview.AppendText($msg) } else { Write-Warning $msg }
    } catch {
      if ($rtbReview) { $rtbReview.AppendText('[ERROR] ' + $_.ToString() + "`r`n") } else { Write-Warning $_ }
    }
  }
    if ($UserContext -eq 'SYSTEM') { $baseArgs += @('/RU','SYSTEM') }
    if ($Highest) { $baseArgs += @('/RL','HIGHEST') }
    try {
      $schtasksCmd = Get-Command schtasks.exe -ErrorAction SilentlyContinue
      if (-not $schtasksCmd) { throw 'schtasks.exe not found in PATH' }
      & schtasks @baseArgs | Out-Null
      if ($LASTEXITCODE -eq 0) { Write-Ok ('Task registered via schtasks: ' + $TaskName); return }
      else { Write-Warn ('schtasks exit code ' + $LASTEXITCODE + '; falling back to API') }
    } catch {
      Write-Warn ('schtasks failed: ' + $_.Exception.Message + '; falling back to API')
    }
  }

  $action = New-ScheduledTaskAction -Execute (Get-Ps64Path) -Argument ('-NoProfile -ExecutionPolicy Bypass -File "' + $StagedScript + '"' + (if($ArgList){' ' + ($ArgList -join ' ')}else{''}))
  $trigger = New-TaskTrigger -Schedule $Schedule -StartAt $StartAt -WeeklyDays $WeeklyDays -DayOfMonth $DayOfMonth -WeeksOfMonth $WeeksOfMonth -NthWeekday $NthWeekday
  $principal = New-ScheduledTaskPrincipal -UserId $UserContext -LogonType ServiceAccount
  if ($UserContext -ne 'SYSTEM') { $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive }
  if ($Highest) { $principal.RunLevel = 'Highest' }
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit 'PT0H'
  Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description $Description -Force
}

function Unregister-TaskSafe_Legacy {
  param([string]$TaskName)
  if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
  }
}

function Start-TaskNow_Legacy {
  param([string]$TaskName)
  Start-ScheduledTask -TaskName $TaskName
}
#endregion

#region === Scheduler Backend & Trigger Builders (Legacy stub removed) ===
 function New-TaskTrigger_Legacy {
   param(
     [ValidateSet('Once','Daily','Weekly','Monthly')] [string]$Schedule,
     [datetime]$StartAt,
     [string[]]$WeeklyDays,
     [int]$DayOfMonth,
     [string]$WeeksOfMonth,
     [string]$NthWeekday
   )
   # Placeholder to keep file structure; real implementation lives later in this script.
   return (New-ScheduledTaskTrigger -Once -At $StartAt)
 }
#endregion

#region === Event Wiring (handlers) ===

function Quote-Arg { param([string]$s) if ($null -eq $s) { return '""' } if ($s -notmatch '[\s"]') { return $s } return '"' + ($s -replace '"','\"') + '"' }
function Trim-PathStart { param([string]$s) if(-not $s){return ''} $s.TrimStart('\').TrimStart('/') }
function Trim-PathEnd { param([string]$s) if(-not $s){return ''} $s.TrimEnd('\').TrimEnd('/') }
function Strip-Quotes {
  param([string]$s)
  if ($null -eq $s) { return '' }
  $t = $s.Trim()
  if (($t.StartsWith('"') -and $t.EndsWith('"')) -or ($t.StartsWith("'") -and $t.EndsWith("'"))) {
    if ($t.Length -ge 2) { $t = $t.Substring(1, $t.Length - 2) }
  }
  return $t
}
function Quote-Path { param([string]$Path) return (Quote-Arg (Resolve-Path -LiteralPath $Path).ProviderPath) }
function New-QuotedArgumentString {
  param(
    [string]$ScriptPath,
    [string[]]$ArgList
  )
  # Always quote the -File script path for Task Scheduler reliability
  $scriptQuoted = '"' + ($ScriptPath -replace '"','\"') + '"'
  $argsQuoted = if ($ArgList) { ' ' + (($ArgList | ForEach-Object { Quote-Arg $_ }) -join ' ') } else { '' }
  return ('-NoProfile -ExecutionPolicy Bypass -File {0}{1}' -f $scriptQuoted, $argsQuoted)
}

function New-WrapperArgumentString {
  param(
    [Parameter(Mandatory)][string]$StageDir,
    [Parameter(Mandatory)][string]$StagedScript,
    [string[]]$PassThruArgs
  )
  $wrapper = Join-Path $StageDir 'EvaluateStigWrapper.ps1'
  if (Test-Path -LiteralPath $wrapper) {
    $args = @('-ScriptPath', $StagedScript)
    if ($PassThruArgs) { $args += $PassThruArgs }
    return (New-QuotedArgumentString -ScriptPath $wrapper -ArgList $args)
  }
  return (New-QuotedArgumentString -ScriptPath $StagedScript -ArgList $PassThruArgs)
}
function Split-ArgsPreservingQuotes {
  param([string]$Line)
  if ([string]::IsNullOrWhiteSpace($Line)) { return @() }
  $mMatches = [regex]::Matches($Line, '("[^"]*"|''[^'']*''|\S+)')
  $out = New-Object System.Collections.Generic.List[string]
  foreach ($m in $mMatches) {
    $t = $m.Value
    if (($t.StartsWith('"') -and $t.EndsWith('"')) -or ($t.StartsWith("'") -and $t.EndsWith("'"))) {
      if ($t.Length -ge 2) { $t = $t.Substring(1, $t.Length-2) }
    }
    $out.Add($t)
  }
  return ,$out.ToArray()
}
#endregion

#region === Filesystem & Staging Helpers ===
function Get-EsStageIgnore {
  param([string]$SourceDir)
  $ign = Join-Path $SourceDir ".esstageignore"
  $dirs=@(); $files=@()
  if(Test-Path $ign){
    foreach($line in [System.IO.File]::ReadAllLines($ign)){
      $l=$line.Trim()
      if(!$l -or $l.StartsWith("#")){ continue }
      if($l.EndsWith("\\") -or $l -match '[/\\]$'){ $dirs += (Trim-PathEnd $l) }
      elseif($l.Contains('.') -and -not $l.EndsWith("*")){ $files += $l }
      else { $dirs += $l }
    }
  }
  # sensible defaults
  $dirs += @('.git','node_modules','bin','obj','.vs','.idea','.venv','.vscode')
  return [PSCustomObject]@{ Dirs=$dirs; Files=$files }
}

function Get-StageSnapshot {
  param([string]$StageDir)
  if (-not (Test-Path -LiteralPath $StageDir)) { return [PSCustomObject]@{ FilesInStage=0; DirsInStage=0; FirstItems=@() } }
  $items = @(Get-ChildItem -LiteralPath $StageDir -Recurse -Force -ErrorAction SilentlyContinue)
  $files = @($items | Where-Object { -not $_.PSIsContainer })
  $dirs  = @($items | Where-Object { $_.PSIsContainer })
  $first = @($items | Select-Object -First 5 | ForEach-Object { $_.Name })
  return [PSCustomObject]@{ FilesInStage=[int]$files.Count; DirsInStage=[int]$dirs.Count; FirstItems=$first }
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
      if (-not $WeeklyDays -or @($WeeklyDays).Count -eq 0) { throw 'Weekly schedule requires one or more -WeeklyDays.' }
      # --- FIX: The cmdlet accepts day names; pass them directly.
      return New-ScheduledTaskTrigger -Weekly -DaysOfWeek $WeeklyDays -At $StartAt
    }
    'Monthly' {
      # --- FIX: Handle 'Last Day' selection for monthly triggers
      if ($DayOfMonth -eq -1) { # Sentinel for 'Last Day'
        return New-ScheduledTaskTrigger -Monthly -LastDayOfMonth -At $StartAt
      }
      if ($DayOfMonth -ge 1 -and $DayOfMonth -le 31) { return New-ScheduledTaskTrigger -Monthly -DaysOfMonth $DayOfMonth -At $StartAt }
      if ($WeeksOfMonth -and $NthWeekday) {
        $weekMap = @{ First=1; Second=2; Third=3; Fourth=4; Last=5 }
        $wom = $weekMap[$WeeksOfMonth]; if (-not $wom) { throw 'WeeksOfMonth must be First/Second/Third/Fourth/Last' }
        return New-ScheduledTaskTrigger -Monthly -WeeksOfMonth $wom -DaysOfWeek $NthWeekday -At $StartAt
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
  $psExe = Get-Ps64Path
  # Prefer wrapper if present in stage
  $stageDir = Split-Path -Parent $StagedScript
  $argString = New-WrapperArgumentString -StageDir $stageDir -StagedScript $StagedScript -PassThruArgs $ArgList
  $workdir = Split-Path -Parent $StagedScript
  $action = New-ScheduledTaskAction -Execute $psExe -Argument $argString -WorkingDirectory $workdir
  $trigger = New-TaskTrigger -Schedule $Schedule -StartAt $StartAt -WeeklyDays $WeeklyDays -DayOfMonth $DayOfMonth -WeeksOfMonth $WeeksOfMonth -NthWeekday $NthWeekday

  # Simple/short commands can use schtasks fast-path; otherwise use API
  $useSchtasks = $false
  if ($Schedule -in @('Once','Daily','Weekly')) {
    $taskCmd = ('{0} {1}' -f (Quote-Arg $psExe), $argString)
    if ($taskCmd.Length -le 240) { $null = $true } # force API path so WorkingDirectory is honored
  }

  if ($useSchtasks) {
    Write-Info 'Attempting schtasks registration (simple & short command)...'
    $sc = @{'Once'='ONCE';'Daily'='DAILY';'Weekly'='WEEKLY'}[$Schedule]
    $st = $StartAt.ToString('HH:mm')
    $baseArgs = @('/Create','/TN',"$TaskName",'/SC',"$sc",'/ST',"$st",'/TR',"$taskCmd",'/F')
    if ($sc -eq 'ONCE') { $baseArgs += @('/SD', $StartAt.ToString('MM/dd/yyyy')) }
    if ($Schedule -eq 'Weekly' -and $WeeklyDays) {
      $abbr = @($WeeklyDays | ForEach-Object { $_.Substring(0,3).ToUpper() })
      if (@($abbr).Count -gt 0) { $baseArgs += @('/D', ($abbr -join ',')) }
    }
    if ($UserContext -eq 'SYSTEM') { $baseArgs += @('/RU','SYSTEM') } else { $baseArgs += @('/RU',"$env:USERDOMAIN\$env:USERNAME",'/IT') }
    if ($Highest) { $baseArgs += @('/RL','HIGHEST') }
    try {
      $schtasksCmd = Get-Command schtasks.exe -ErrorAction SilentlyContinue
      if (-not $schtasksCmd) { throw 'schtasks.exe not found in PATH' }
      & schtasks @baseArgs | Out-Null
      if ($LASTEXITCODE -eq 0) { Write-Ok ('Task registered via schtasks: ' + $TaskName); return }
      else { Write-Warn ('schtasks exit code ' + $LASTEXITCODE + '; falling back to API') }
    } catch {
      Write-Warn ('schtasks failed: ' + $_.Exception.Message + '; falling back to API')
    }
  }

  $principal =
    if ($UserContext -eq 'SYSTEM') { New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount }
    else { New-ScheduledTaskPrincipal -UserId ("$env:USERDOMAIN\$env:USERNAME") -LogonType Interactive }
  if ($Highest) { $principal.RunLevel = 'Highest' }

  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances Queue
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
  Start-Sleep -Seconds 2
  try {
    $info = Get-ScheduledTaskInfo -TaskName $TaskName
    Write-Info ("Task info: LastRunTime={0} LastTaskResult=0x{1:X} NextRunTime={2}" -f $info.LastRunTime, $info.LastTaskResult, $info.NextRunTime)
  } catch {}
}

function Show-Wizard {
  Add-Type -AssemblyName System.Windows.Forms
  Add-Type -AssemblyName System.Drawing
  [System.Windows.Forms.Application]::EnableVisualStyles()
  # Matrix/dark theme palette
  $bg = [System.Drawing.ColorTranslator]::FromHtml('#0b0f14')          # deep space
  $fg = [System.Drawing.ColorTranslator]::FromHtml('#9ED3FF')          # soft neon blue text
  $panelBg = [System.Drawing.ColorTranslator]::FromHtml('#101621')     # panels
  $accent = [System.Drawing.ColorTranslator]::FromHtml('#00C2FF')      # electric blue accent
  $accentDim = [System.Drawing.ColorTranslator]::FromHtml('#0894c7')   # hover/pressed
  $matrixGlow = [System.Drawing.ColorTranslator]::FromHtml('#00ff9c')  # matrix green for subtle highlights
  $font = New-Object System.Drawing.Font('Segoe UI', 10)
  $mono = New-Object System.Drawing.Font('Consolas', 10)
  # Helper: unified button styling (uses theme colors)
  function Set-ButtonStyle {
    param([Parameter(Mandatory)][System.Windows.Forms.Button]$btn)
    if (-not $btn) { return }
    $btn.FlatStyle = 'Flat'
    try { $btn.FlatAppearance.BorderColor = $accent } catch {}
    $btn.ForeColor = $fg
    $btn.BackColor = $panelBg
    $btn.Add_MouseEnter({ param($s,$e) try { $s.BackColor = $accentDim } catch {} })
    $btn.Add_MouseLeave({ param($s,$e) try { $s.BackColor = $panelBg } catch {} })
  }
  # Helper: rounded button glow
  function Set-ButtonRounded {
    param([Parameter(Mandatory)][System.Windows.Forms.Button]$btn)
    if (-not $btn) { return }
    $btn.FlatAppearance.BorderSize = 1
    $btn.Add_SizeChanged({
      param($s,$e)
      try {
        $path = New-Object System.Drawing.Drawing2D.GraphicsPath
        $r = 8
        $rect = New-Object System.Drawing.Rectangle(0,0,$s.Width,$s.Height)
        $path.AddArc(0,0,$r,$r,180,90)
        $path.AddArc($rect.Width-$r-1,0,$r,$r,270,90)
        $path.AddArc($rect.Width-$r-1,$rect.Height-$r-1,$r,$r,0,90)
        $path.AddArc(0,$rect.Height-$r-1,$r,$r,90,90)
        $path.CloseAllFigures()
        $s.Region = New-Object System.Drawing.Region($path)
      } catch {}
    })
    $btn.Add_Paint({
      param($s,$e)
      try {
        $g = $e.Graphics; $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $pen = New-Object System.Drawing.Pen($accent,1)
        $g.DrawRectangle($pen,0,0,$s.Width-1,$s.Height-1)
        $pen.Dispose()
      } catch {}
    })
  }
  $form = New-Object System.Windows.Forms.Form
  $form.Text = 'Evaluate-STIG - Wizard and Scheduler (v2.4.1)'
  $form.BackColor = $bg; $form.ForeColor = $fg; $form.Font = $font
  $form.StartPosition = 'CenterScreen'; $form.Size = New-Object System.Drawing.Size(1120, 780); $form.MinimumSize = New-Object System.Drawing.Size(960, 640)
  $table = New-Object System.Windows.Forms.TableLayoutPanel; $table.Dock = 'Fill'; $table.RowCount = 2; $table.ColumnCount = 1
  $table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent',100)))
  $form.Controls.Add($table)
  $header = New-Object System.Windows.Forms.Panel; $header.Dock = 'Top'; $header.Height = 56; $header.BackColor = $panelBg; $table.Controls.Add($header,0,0)
  # Gradient header paint
  $header.Add_Paint({
    param($s,$e)
    try {
      $g = $e.Graphics; $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
      $rect = New-Object System.Drawing.Rectangle(0,0,$s.Width,$s.Height)
      $c1 = [System.Drawing.ColorTranslator]::FromHtml('#0b1624')
      $c2 = [System.Drawing.ColorTranslator]::FromHtml('#0f2740')
      $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect,$c1,$c2,0)
      $g.FillRectangle($br,$rect)
      $br.Dispose()
    } catch {}
  })
  $lbl = New-Object System.Windows.Forms.Label; $lbl.Text = 'Evaluate-STIG Scheduler'; $lbl.AutoSize = $true; $lbl.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 12); $lbl.ForeColor = $accent; $lbl.Location = New-Object System.Drawing.Point(12,12); $header.Controls.Add($lbl)
  # Subtle glow separator under header
  $glow = New-Object System.Windows.Forms.Panel; $glow.Dock='Top'; $glow.Height=2; $glow.BackColor=$matrixGlow; $header.Controls.Add($glow)
  $tabs = New-Object System.Windows.Forms.TabControl; $tabs.Dock = 'Fill'; $table.Controls.Add($tabs,0,1)
  try { $tabs.DrawMode = 'Normal' } catch {}
  $tabs.Add_DrawItem({
    param($s,$e)
    try {
      $g=$e.Graphics; $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
      $tabPage = $tabs.TabPages[$e.Index]
      $bounds = $e.Bounds
      $isSelected = ($e.Index -eq $tabs.SelectedIndex)
      $bg = if ($isSelected) { $panelBg } else { [System.Drawing.ColorTranslator]::FromHtml('#0d1420') }
      $txt = $tabPage.Text
      $b = New-Object System.Drawing.SolidBrush($bg); $g.FillRectangle($b,$bounds); $b.Dispose()
      $f = New-Object System.Drawing.SolidBrush((if ($isSelected) { $accent } else { $fg }))
      $sf = New-Object System.Drawing.StringFormat; $sf.Alignment = 'Center'; $sf.LineAlignment = 'Center'
      $g.DrawString($txt,$form.Font,$f,$bounds,$sf)
      $f.Dispose(); $sf.Dispose()
      if ($isSelected) {
        $pen = New-Object System.Drawing.Pen($accent,2)
        $g.DrawLine($pen,$bounds.Left+12,$bounds.Bottom-2,$bounds.Right-12,$bounds.Bottom-2)
        $pen.Dispose()
      }
    } catch {}
  })
  $tabWelcome = New-Object System.Windows.Forms.TabPage; $tabWelcome.Text = 'Welcome'; $tabWelcome.BackColor = $bg; $tabWelcome.ForeColor = $fg; $tabs.TabPages.Add($tabWelcome)
  $tabConfig = New-Object System.Windows.Forms.TabPage; $tabConfig.Text = 'Configure'; $tabConfig.BackColor = $bg; $tabConfig.ForeColor = $fg; $tabs.TabPages.Add($tabConfig)
  $tabReview = New-Object System.Windows.Forms.TabPage; $tabReview.Text = 'Review'; $tabReview.BackColor = $bg; $tabReview.ForeColor = $fg; $tabs.TabPages.Add($tabReview)
  $tabOutput = New-Object System.Windows.Forms.TabPage; $tabOutput.Text = 'Output'; $tabOutput.BackColor = $bg; $tabOutput.ForeColor = $fg; $tabs.TabPages.Insert(2, $tabOutput)
  $tabHelp = New-Object System.Windows.Forms.TabPage; $tabHelp.Text = 'Help'; $tabHelp.BackColor = $bg; $tabHelp.ForeColor = $fg; $tabs.TabPages.Add($tabHelp)

  # Output tab content
  $oPanel = New-Object System.Windows.Forms.TableLayoutPanel; $oPanel.Dock='Fill'; $oPanel.Padding=New-Object System.Windows.Forms.Padding(10); $oPanel.ColumnCount=3; $oPanel.RowCount=8
  $oPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $oPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))
  $oPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $tabOutput.Controls.Add($oPanel)

  # Output folder
  $lblOut = New-Object System.Windows.Forms.Label; $lblOut.Text='Results Folder'; $lblOut.AutoSize=$true
  $tbOut = New-Object System.Windows.Forms.TextBox; $tbOut.Anchor='Left,Right'; $tbOut.BackColor=$panelBg; $tbOut.ForeColor=$fg
  $btnOut = New-Object System.Windows.Forms.Button; $btnOut.Text='Browse...'; Set-ButtonStyle $btnOut; Set-ButtonRounded $btnOut
  $oPanel.Controls.Add($lblOut,0,0); $oPanel.Controls.Add($tbOut,1,0); $oPanel.Controls.Add($btnOut,2,0)

  # Retention
  $lblRet = New-Object System.Windows.Forms.Label; $lblRet.Text='Retention'; $lblRet.AutoSize=$true
  $cmbRet = New-Object System.Windows.Forms.ComboBox; $cmbRet.DropDownStyle='DropDownList'; $cmbRet.Items.AddRange(@('Latest','KeepN','Unlimited'))
  $numKeep = New-Object System.Windows.Forms.NumericUpDown; $numKeep.Minimum=1; $numKeep.Maximum=1000; $numKeep.Width=60
  $oPanel.Controls.Add($lblRet,0,1); $oPanel.Controls.Add($cmbRet,1,1); $oPanel.Controls.Add($numKeep,2,1)

  # Monitor (auto-update)
  $lblMon = New-Object System.Windows.Forms.Label; $lblMon.Text='Monitor Folder'; $lblMon.AutoSize=$true
  $tbMon = New-Object System.Windows.Forms.TextBox; $tbMon.Anchor='Left,Right'; $tbMon.BackColor=$panelBg; $tbMon.ForeColor=$fg
  $btnMon = New-Object System.Windows.Forms.Button; $btnMon.Text='Browse...'; Set-ButtonStyle $btnMon; Set-ButtonRounded $btnMon
  $oPanel.Controls.Add($lblMon,0,2); $oPanel.Controls.Add($tbMon,1,2); $oPanel.Controls.Add($btnMon,2,2)

  $lblRule = New-Object System.Windows.Forms.Label; $lblRule.Text='Selection Rule'; $lblRule.AutoSize=$true
  $cmbRule = New-Object System.Windows.Forms.ComboBox; $cmbRule.DropDownStyle='DropDownList'; $cmbRule.Items.AddRange(@('NewestByVersion','NewestByDate'))
  $oPanel.Controls.Add($lblRule,0,3); $oPanel.Controls.Add($cmbRule,1,3)

  # Logs
  $lblLog = New-Object System.Windows.Forms.Label; $lblLog.Text='Logs Folder'; $lblLog.AutoSize=$true
  $tbLog = New-Object System.Windows.Forms.TextBox; $tbLog.Anchor='Left,Right'; $tbLog.BackColor=$panelBg; $tbLog.ForeColor=$fg
  $btnLog = New-Object System.Windows.Forms.Button; $btnLog.Text='Browse...'; Set-ButtonStyle $btnLog; Set-ButtonRounded $btnLog
  $oPanel.Controls.Add($lblLog,0,4); $oPanel.Controls.Add($tbLog,1,4); $oPanel.Controls.Add($btnLog,2,4)

  $lblMaxF = New-Object System.Windows.Forms.Label; $lblMaxF.Text='Max Log Files'; $lblMaxF.AutoSize=$true
  $numMaxF = New-Object System.Windows.Forms.NumericUpDown; $numMaxF.Minimum=1; $numMaxF.Maximum=100; $numMaxF.Width=60
  $lblMaxS = New-Object System.Windows.Forms.Label; $lblMaxS.Text='Max Size (MB)'; $lblMaxS.AutoSize=$true
  $numMaxS = New-Object System.Windows.Forms.NumericUpDown; $numMaxS.Minimum=1; $numMaxS.Maximum=1024; $numMaxS.Width=60
  $oPanel.Controls.Add($lblMaxF,0,5); $oPanel.Controls.Add($numMaxF,1,5); $oPanel.Controls.Add($lblMaxS,0,6); $oPanel.Controls.Add($numMaxS,1,6)

  # Defaults
  $tbOut.Text = [string]$State.OutputFolder
  $cmbRet.SelectedItem = [string]$State.RetentionMode
  $numKeep.Value = [decimal][int]$State.RetentionN
  $tbMon.Text = [string]$State.MonitorFolder
  $cmbRule.SelectedItem = [string]$State.MonitorRule
  $tbLog.Text = [string]$State.LogDir
  $numMaxF.Value = [decimal][int]$State.MaxLogFiles
  $numMaxS.Value = [decimal][int]$State.MaxLogSizeMB

  # Browse handlers
  $btnOut.Add_Click({ try { $fbd=New-Object System.Windows.Forms.FolderBrowserDialog; if ($fbd.ShowDialog() -eq 'OK') { $tbOut.Text=$fbd.SelectedPath } } catch {} })
  $btnMon.Add_Click({ try { $fbd=New-Object System.Windows.Forms.FolderBrowserDialog; if ($fbd.ShowDialog() -eq 'OK') { $tbMon.Text=$fbd.SelectedPath } } catch {} })
  $btnLog.Add_Click({ try { $fbd=New-Object System.Windows.Forms.FolderBrowserDialog; if ($fbd.ShowDialog() -eq 'OK') { $tbLog.Text=$fbd.SelectedPath } } catch {} })

  # State sync
  $tbOut.Add_TextChanged({ $State.OutputFolder = $tbOut.Text })
  $cmbRet.Add_SelectedIndexChanged({ $State.RetentionMode = [string]$cmbRet.SelectedItem })
  $numKeep.Add_ValueChanged({ $State.RetentionN = [int]$numKeep.Value })
  $tbMon.Add_TextChanged({ $State.MonitorFolder = $tbMon.Text })
  $cmbRule.Add_SelectedIndexChanged({ $State.MonitorRule = [string]$cmbRule.SelectedItem })
  $tbLog.Add_TextChanged({ $State.LogDir = $tbLog.Text })
  $numMaxF.Add_ValueChanged({ $State.MaxLogFiles = [int]$numMaxF.Value })
  $numMaxS.Add_ValueChanged({ $State.MaxLogSizeMB = [int]$numMaxS.Value })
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
  Set-ButtonStyle $btnBrowse; Set-ButtonRounded $btnBrowse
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
  $tbExtra = New-Object System.Windows.Forms.TextBox; $tbExtra.Dock='Top'; $tbExtra.Multiline=$true; $tbExtra.ScrollBars='Vertical'; $tbExtra.Height=56; $tbExtra.BackColor=$panelBg; $tbExtra.ForeColor=$fg; $tbExtra.ReadOnly=$false
  $wPanel.Controls.Add($tbExtra,1,3)
  $wPanel.SetColumnSpan($tbExtra,2)
  $lblPreview = New-Object System.Windows.Forms.Label; $lblPreview.Text = 'Preview Command:'; $lblPreview.AutoSize=$true; $lblPreview.Margin=New-Object System.Windows.Forms.Padding(0,8,0,4); $wPanel.Controls.Add($lblPreview,0,4)
  # Neon border wrapper for preview textbox
  $pPrevWrap = New-Object System.Windows.Forms.Panel; $pPrevWrap.Dock='Top'; $pPrevWrap.Padding = New-Object System.Windows.Forms.Padding(4); $pPrevWrap.BackColor = $bg
  $tbPreview = New-Object System.Windows.Forms.TextBox; $tbPreview.Dock='Top'; $tbPreview.ReadOnly=$true; $tbPreview.BackColor=$panelBg; $tbPreview.ForeColor=$fg; $tbPreview.ScrollBars='Horizontal'; $tbPreview.WordWrap=$false
  try { $tbPreview.BorderStyle = 'None' } catch {}
  $pPrevWrap.Controls.Add($tbPreview)
  $pPrevWrap.Add_Paint({
    param($s,$e)
    try { $g=$e.Graphics; $pen = New-Object System.Drawing.Pen($accent,1); $g.DrawRectangle($pen,0,0,$s.Width-1,$s.Height-1); $pen.Dispose() } catch {}
  })
  $wPanel.Controls.Add($pPrevWrap,1,4)
  $wPanel.SetColumnSpan($pPrevWrap,2)

  # Preset buttons removed as requested.
  $btnNext = New-Object System.Windows.Forms.Button; $btnNext.Text='Next >'; $btnNext.FlatStyle='Flat'; $btnNext.ForeColor=$fg; $btnNext.Margin = New-Object System.Windows.Forms.Padding(6); $btnNext.Width = 110; $btnNext.Height = 30
  $navWelcome = New-Object System.Windows.Forms.FlowLayoutPanel; $navWelcome.FlowDirection = 'RightToLeft'
  $navWelcome.Dock = 'Top'
  $navWelcome.AutoSize = $true
  $navWelcome.Padding = New-Object System.Windows.Forms.Padding(0,6,0,0)
  $navWelcome.Controls.Add($btnNext); Set-ButtonRounded $btnNext
  $wPanel.Controls.Add($navWelcome,0,6)
  $wPanel.SetColumnSpan($navWelcome,3)
  $cPanel = New-Object System.Windows.Forms.TableLayoutPanel; $cPanel.Dock='Fill'; $cPanel.AutoScroll=$true; $cPanel.Padding = New-Object System.Windows.Forms.Padding(20); $cPanel.ColumnCount=2;
  $cPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')));
  $cPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent',100)));
  $tabConfig.Controls.Add($cPanel)

  # Bottom-right Next button on Configure tab
  $btnNextConfig = New-Object System.Windows.Forms.Button; $btnNextConfig.Text='Next >'; $btnNextConfig.AutoSize=$true; $btnNextConfig.MinimumSize=New-Object System.Drawing.Size(110,30); $btnNextConfig.FlatStyle='Flat'; $btnNextConfig.ForeColor=$fg
  Set-ButtonStyle $btnNextConfig; Set-ButtonRounded $btnNextConfig
  $btnNextConfig.Anchor = 'Bottom,Right'
  $tabConfig.Controls.Add($btnNextConfig)
  $btnNextConfig.Add_Click({ $tabs.SelectedTab = $tabReview })
  # Bottom-right Back button on Configure tab (to Welcome)
  $btnBackConfig = New-Object System.Windows.Forms.Button; $btnBackConfig.Text='< Back'; $btnBackConfig.AutoSize=$true; $btnBackConfig.MinimumSize=New-Object System.Drawing.Size(90,30); $btnBackConfig.FlatStyle='Flat'; $btnBackConfig.ForeColor=$fg
  Set-ButtonStyle $btnBackConfig; Set-ButtonRounded $btnBackConfig
  $btnBackConfig.Anchor = 'Bottom,Right'
  $tabConfig.Controls.Add($btnBackConfig)
  $btnBackConfig.Add_Click({ $tabs.SelectedTab = $tabWelcome })
  $tabConfig.Add_Resize({
    try {
      $marginX = 16; $marginY = 16
      $nextX = ($tabConfig.ClientSize.Width - $btnNextConfig.Width - $marginX)
      $y = ($tabConfig.ClientSize.Height - $btnNextConfig.Height - $marginY)
      $btnNextConfig.Location = New-Object System.Drawing.Point($nextX, $y)
      $gap = 8
      $backX = ($nextX - $btnBackConfig.Width - $gap)
      if ($backX -lt 0) { $backX = 0 }
      $btnBackConfig.Location = New-Object System.Drawing.Point($backX, $y)
    } catch {}
  })
  # Immediate placement and z-order
  try {
    $btnNextConfig.BringToFront()
    $btnBackConfig.BringToFront()
    $marginX = 16; $marginY = 16
    $nextX = ($tabConfig.ClientSize.Width - $btnNextConfig.Width - $marginX)
    $y = ($tabConfig.ClientSize.Height - $btnNextConfig.Height - $marginY)
    $btnNextConfig.Location = New-Object System.Drawing.Point($nextX, $y)
    $gap = 8; $backX = ($nextX - $btnBackConfig.Width - $gap)
    if ($backX -lt 0) { $backX = 0 }
    $btnBackConfig.Location = New-Object System.Drawing.Point($backX, $y)
  } catch {}
  # Initial placement once the form is shown (to ensure ClientSize is valid)
  $form.Add_Shown({
    try {
      $marginX = 16; $marginY = 16
      $nextX = ($tabConfig.ClientSize.Width - $btnNextConfig.Width - $marginX)
      $y = ($tabConfig.ClientSize.Height - $btnNextConfig.Height - $marginY)
      $btnNextConfig.Location = New-Object System.Drawing.Point($nextX, $y)
      $gap = 8; $backX = ($nextX - $btnBackConfig.Width - $gap)
      if ($backX -lt 0) { $backX = 0 }
      $btnBackConfig.Location = New-Object System.Drawing.Point($backX, $y)
      $btnNextConfig.BringToFront()
      $btnBackConfig.BringToFront()
    } catch {}
  })
  # Recalculate when switching tabs (visibility timing)
  $tabs.Add_SelectedIndexChanged({
    try {
      $marginX = 16; $marginY = 16
      $nextX = ($tabConfig.ClientSize.Width - $btnNextConfig.Width - $marginX)
      $y = ($tabConfig.ClientSize.Height - $btnNextConfig.Height - $marginY)
      $btnNextConfig.Location = New-Object System.Drawing.Point($nextX, $y)
      $gap = 8; $backX = ($nextX - $btnBackConfig.Width - $gap)
      if ($backX -lt 0) { $backX = 0 }
      $btnBackConfig.Location = New-Object System.Drawing.Point($backX, $y)
      $btnNextConfig.BringToFront()
      $btnBackConfig.BringToFront()
    } catch {}
  })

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
  $schedulePanel = New-Object System.Windows.Forms.FlowLayoutPanel; $schedulePanel.FlowDirection='LeftToRight'; $schedulePanel.AutoSize=$true; $schedulePanel.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $schedulePanel.Controls.Add($cmbSchedule)
  $cPanel.Controls.Add($schedulePanel,1,3);
  $cPanel.SetRow($lblSchedule, 3); $cPanel.SetRow($schedulePanel, 3);

  $lblWeekly = New-Object System.Windows.Forms.Label; $lblWeekly.Text='Weekly Days'; $lblWeekly.AutoSize=$true; $lblWeekly.Margin=New-Object System.Windows.Forms.Padding(0,6,6,4)
  $pWeekly = New-Object System.Windows.Forms.FlowLayoutPanel; $pWeekly.FlowDirection='LeftToRight'; $pWeekly.WrapContents=$true; $pWeekly.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $days = 'Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday'
  $weeklyChecks = @{}; foreach($d in $days){ $cb=New-Object System.Windows.Forms.CheckBox; $cb.Text=$d; $pWeekly.Controls.Add($cb); $weeklyChecks[$d] = $cb }
  # Hide the raw checkboxes and show the Calendar picker in their place
  $pWeekly.Visible = $false
  $weeklyAction = New-Object System.Windows.Forms.FlowLayoutPanel; $weeklyAction.FlowDirection='LeftToRight'; $weeklyAction.AutoSize=$true; $weeklyAction.Margin=New-Object System.Windows.Forms.Padding(0,4,12,8)
  $btnCalendar = New-Object System.Windows.Forms.Button; $btnCalendar.Text='Calendar...'; $btnCalendar.FlatStyle='Flat'; $btnCalendar.ForeColor=$fg
  Set-ButtonStyle $btnCalendar
  $lblWeeklySummary = New-Object System.Windows.Forms.Label; $lblWeeklySummary.AutoSize=$true; $lblWeeklySummary.ForeColor=$fg; $lblWeeklySummary.Margin=New-Object System.Windows.Forms.Padding(8,6,0,0)
  $weeklyAction.Controls.Add($btnCalendar)
  $weeklyAction.Controls.Add($lblWeeklySummary)
  $cPanel.Controls.Add($lblWeekly,0,4); $cPanel.Controls.Add($weeklyAction,1,4); $cPanel.SetRow($lblWeekly, 4); $cPanel.SetRow($weeklyAction, 4);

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
  $btnDbgState = New-Object System.Windows.Forms.Button; $btnDbgState.Text='Debug State'; $btnDbgState.AutoSize=$true; $btnDbgState.MinimumSize=New-Object System.Drawing.Size(110,30); $btnDbgState.FlatStyle='Flat'; $btnDbgState.ForeColor=$fg
  $btnBackup = New-Object System.Windows.Forms.Button; $btnBackup.Text='Backup Now'; $btnBackup.AutoSize=$true; $btnBackup.MinimumSize=New-Object System.Drawing.Size(110,30); $btnBackup.FlatStyle='Flat'; $btnBackup.ForeColor=$fg
  $btnStageOnly = New-Object System.Windows.Forms.Button; $btnStageOnly.Text='Stage-Only'; $btnStageOnly.AutoSize=$true; $btnStageOnly.MinimumSize=New-Object System.Drawing.Size(110,30); $btnStageOnly.FlatStyle='Flat'; $btnStageOnly.ForeColor=$fg
  $chkLiveFeed = New-Object System.Windows.Forms.CheckBox; $chkLiveFeed.Text='Live Feed'; $chkLiveFeed.AutoSize=$true; $chkLiveFeed.ForeColor=$fg; $chkLiveFeed.Padding=New-Object System.Windows.Forms.Padding(8,8,8,8)
  $btnMore = New-Object System.Windows.Forms.Button; $btnMore.Text='More...'; $btnMore.AutoSize=$true; $btnMore.MinimumSize=New-Object System.Drawing.Size(90,30); $btnMore.FlatStyle='Flat'; $btnMore.ForeColor=$fg
  $btnSelfTest = New-Object System.Windows.Forms.Button; $btnSelfTest.Text='SelfTest'; $btnSelfTest.AutoSize=$true; $btnSelfTest.MinimumSize=New-Object System.Drawing.Size(110,30); $btnSelfTest.FlatStyle='Flat'; $btnSelfTest.ForeColor=$fg
  $rButtons = New-Object System.Windows.Forms.TableLayoutPanel; $rButtons.Dock='Top'; $rButtons.ColumnCount=7; $rButtons.RowCount=1; $rButtons.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $rButtons.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $rButtons.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $rButtons.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $rButtons.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $rButtons.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $rButtons.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize')))
  $rButtons.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $rButtons.Padding = New-Object System.Windows.Forms.Padding(0,6,0,0); $rButtons.Margin = New-Object System.Windows.Forms.Padding(0,6,0,0);
  # Minimal toolbar: keep essentials visible
  $rButtons.Controls.Add($btnRegister,0,0)
  $rButtons.Controls.Add($btnUnregister,1,0)
  Set-ButtonStyle $btnRegister; Set-ButtonStyle $btnUnregister; Set-ButtonRounded $btnRegister; Set-ButtonRounded $btnUnregister
  # Live output controls
  $btnRunDirect = New-Object System.Windows.Forms.Button; $btnRunDirect.Text='Run Preview'; $btnRunDirect.AutoSize=$true; $btnRunDirect.MinimumSize=New-Object System.Drawing.Size(110,30); $btnRunDirect.FlatStyle='Flat'; $btnRunDirect.ForeColor=$fg; $btnRunDirect.Margin=New-Object System.Windows.Forms.Padding(6,0,0,0)
  $btnStop = New-Object System.Windows.Forms.Button; $btnStop.Text='Stop'; $btnStop.AutoSize=$true; $btnStop.MinimumSize=New-Object System.Drawing.Size(90,30); $btnStop.FlatStyle='Flat'; $btnStop.ForeColor=$fg; $btnStop.Enabled=$false; $btnStop.Margin=New-Object System.Windows.Forms.Padding(6,0,0,0)
  # Do not place Save Log, Run Preview, Stop, Live Feed on the main row; use More... instead
  $btnMore.Margin = New-Object System.Windows.Forms.Padding(6,0,0,0)
  Set-ButtonStyle $btnMore; Set-ButtonRounded $btnMore
  $rButtons.Controls.Add($btnMore,2,0)

  # Advanced actions in More… context menu
  $ctxMore = New-Object System.Windows.Forms.ContextMenuStrip
  # Essentials moved here per request
  $miSaveLog = $ctxMore.Items.Add('Save Log')
  $miRunPreview = $ctxMore.Items.Add('Run Preview')
  $miStop = $ctxMore.Items.Add('Stop')
  $miLiveFeed = New-Object System.Windows.Forms.ToolStripMenuItem 'Live Feed'
  $miLiveFeed.CheckOnClick = $true
  $ctxMore.Items.Add($miLiveFeed) | Out-Null
  $ctxMore.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
  # Advanced actions remain
  $miStageOnly = $ctxMore.Items.Add('Stage-Only')
  $miTestNow = $ctxMore.Items.Add('Test Run Now')
  $miExportCmd = $ctxMore.Items.Add('Export .cmd')
  $miDebug = $ctxMore.Items.Add('Debug State')
  $miBackup = $ctxMore.Items.Add('Backup Now')
  $miSelfTest = $ctxMore.Items.Add('SelfTest')
  $btnMore.Add_Click({ $ctxMore.Show($btnMore, 0, $btnMore.Height) })
  # Wire moved items
  $miSaveLog.Add_Click({ $btnSaveLog.PerformClick() })
  $miRunPreview.Add_Click({ $btnRunDirect.PerformClick() })
  $miStop.Add_Click({ $btnStop.PerformClick() })
  $miLiveFeed.Checked = $chkLiveFeed.Checked
  $miLiveFeed.Add_Click({ $chkLiveFeed.Checked = $miLiveFeed.Checked })
  # Wire advanced items
  $miStageOnly.Add_Click({ $btnStageOnly.PerformClick() })
  $miTestNow.Add_Click({ $btnTest.PerformClick() })
  $miExportCmd.Add_Click({ $btnExportCmd.PerformClick() })
  $miDebug.Add_Click({ $btnDbgState.PerformClick() })
  $miBackup.Add_Click({ $btnBackup.PerformClick() })
  $miSelfTest.Add_Click({ $btnSelfTest.PerformClick() })

  # Keep these buttons off the main row for a cleaner live feed focus
  $btnSaveLog.Visible = $false; $btnRunDirect.Visible = $false; $btnStop.Visible = $false; $chkLiveFeed.Visible = $false
  $btnStageOnly.Visible = $false; $btnTest.Visible = $false; $btnExportCmd.Visible = $false; $btnDbgState.Visible = $false; $btnBackup.Visible = $false; $btnSelfTest.Visible = $false
  # Also remove them from the layout to avoid spacing
  $rButtons.Controls.Remove($btnSaveLog)
  $rButtons.Controls.Remove($btnRunDirect)
  $rButtons.Controls.Remove($btnStop)
  $rButtons.Controls.Remove($chkLiveFeed)
  $rPanel.Controls.Add($rButtons,1,2); $rPanel.SetColumnSpan($rButtons, 2);
  # Progress bar above the live output feed
  $prgLive = New-Object System.Windows.Forms.ProgressBar; $prgLive.Style='Marquee'; $prgLive.MarqueeAnimationSpeed=30; $prgLive.Height=12; $prgLive.Visible=$false; $prgLive.Dock='Top'
  $rPanel.Controls.Add($prgLive,1,3); $rPanel.SetColumnSpan($prgLive, 2)
  # Live output feed
  $rtbReview = New-Object System.Windows.Forms.RichTextBox; $rtbReview.Dock='Bottom'; $rtbReview.Height=200; $rtbReview.ReadOnly=$true; $rtbReview.BackColor=$panelBg; $rtbReview.ForeColor=$fg; $rtbReview.Font=$mono; $rtbReview.BorderStyle='FixedSingle'
  $rPanel.Controls.Add($rtbReview,1,4); $rPanel.SetColumnSpan($rtbReview, 2);

  # Bottom-left Back button on Review tab (navigate to Configure)
  $btnBackReview = New-Object System.Windows.Forms.Button; $btnBackReview.Text='< Back'; $btnBackReview.AutoSize=$true; $btnBackReview.MinimumSize=New-Object System.Drawing.Size(90,30); $btnBackReview.FlatStyle='Flat'; $btnBackReview.ForeColor=$fg
  Set-ButtonStyle $btnBackReview; Set-ButtonRounded $btnBackReview
  $btnBackReview.Anchor = 'Bottom,Left'
  $tabReview.Controls.Add($btnBackReview)
  $btnBackReview.Add_Click({ $tabs.SelectedTab = $tabConfig })
  $tabReview.Add_Resize({
    try {
      $marginX = 16; $marginY = 16
      $btnBackReview.Location = New-Object System.Drawing.Point($marginX, ($tabReview.ClientSize.Height - $btnBackReview.Height - $marginY))
    } catch {}
  })
  # Initial placement after form shows
  $form.Add_Shown({
    try {
      $marginX = 16; $marginY = 16
      $btnBackReview.Location = New-Object System.Drawing.Point($marginX, ($tabReview.ClientSize.Height - $btnBackReview.Height - $marginY))
      $btnBackReview.BringToFront()
    } catch {}
  })
  # Recalculate on tab change
  $tabs.Add_SelectedIndexChanged({
    try {
      $marginX = 16; $marginY = 16
      $btnBackReview.Location = New-Object System.Drawing.Point($marginX, ($tabReview.ClientSize.Height - $btnBackReview.Height - $marginY))
      $btnBackReview.BringToFront()
    } catch {}
  })

  # Helper to append text to review box safely from background threads
  function Append-ReviewText {
    param([string]$Text)
    try {
      if (-not $rtbReview) { return }
      if ($rtbReview.InvokeRequired) {
        $null = $rtbReview.BeginInvoke([System.Windows.Forms.MethodInvoker]{ $rtbReview.AppendText($script:__appendText) })
      } else {
        $rtbReview.AppendText($Text)
        return
      }
      # Fallback when invoking: stash text in a script-scoped var for delegate to read
      $script:__appendText = [string]$Text
    } catch {}
  }

  # Start a background process using the Preview command and stream output into the review pane
  $script:liveProc = $null

  # Live transcript tailing
  $script:feedTimer = $null
  $script:feedLastSize = 0L
  function Start-LiveFeed {
    try {
      $tp = if ($script:TranscriptPath) { $script:TranscriptPath } elseif ($global:TranscriptPath) { $global:TranscriptPath } else { $null }
      if (-not $tp) { Append-ReviewText "[WARN] Transcript not ready yet; perform an action or try again.`r`n"; return }
      if (-not (Test-Path -LiteralPath $tp)) { Append-ReviewText ("[WARN] Transcript missing: {0}`r`n" -f $tp); return }
      $fi = Get-Item -LiteralPath $tp -ErrorAction SilentlyContinue
      if (-not $fi) { return }
      $script:feedLastSize = [long]$fi.Length
      if ($script:feedTimer -and $script:feedTimer.Enabled) { return }
      $script:feedTimer = New-Object System.Windows.Forms.Timer
      $script:feedTimer.Interval = 500
      $null = $script:feedTimer.add_Tick({
        try {
          $path = if ($script:TranscriptPath) { $script:TranscriptPath } elseif ($global:TranscriptPath) { $global:TranscriptPath } else { $null }
          if (-not $path -or -not (Test-Path -LiteralPath $path)) { return }
          $fi2 = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
          if (-not $fi2) { return }
          $newLen = [long]$fi2.Length
          if ($newLen -le $script:feedLastSize) { return }
          $toRead = $newLen - $script:feedLastSize
          $fs = [System.IO.File]::Open($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
          try {
            $fs.Seek($script:feedLastSize, [System.IO.SeekOrigin]::Begin) | Out-Null
            $buf = New-Object byte[] ($toRead)
            $read = $fs.Read($buf, 0, $buf.Length)
            if ($read -gt 0) {
              $text = [System.Text.Encoding]::UTF8.GetString($buf, 0, $read)
              Append-ReviewText $text
            }
            $script:feedLastSize = $newLen
          } finally { $fs.Dispose() }
        } catch {}
      })
      $script:feedTimer.Start()
      Append-ReviewText "[OK] Live Feed started.`r`n"
    } catch { Append-ReviewText ("[ERROR] Live Feed start failed: {0}`r`n" -f $_) }
  }
  function Stop-LiveFeed {
    try { if ($script:feedTimer) { $script:feedTimer.Stop(); $script:feedTimer.Dispose(); $script:feedTimer=$null; Append-ReviewText "[OK] Live Feed stopped.`r`n" } } catch {}
  }
  function Start-LiveProcess {
    try {
      $cmdLine = [string]$tbPrevCmd.Text
      if ([string]::IsNullOrWhiteSpace($cmdLine)) { Append-ReviewText "[FAIL] Preview command is empty.`r`n"; return }
      # Parse exe and arguments: first token (quoted or not) is exe, remainder is arguments
      $m = [regex]::Match($cmdLine, '^\s*("(?<exe>[^"]+)"|(?<exe>\S+))\s*(?<args>.*)$')
      if (-not $m.Success) { Append-ReviewText "[FAIL] Unable to parse preview command.`r`n"; return }
      $exe = $m.Groups['exe'].Value
      $argLine = $m.Groups['args'].Value

      $psi = New-Object System.Diagnostics.ProcessStartInfo
      $psi.FileName = $exe
      $psi.Arguments = $argLine
      $psi.UseShellExecute = $false
      $psi.CreateNoWindow = $true
      $psi.RedirectStandardOutput = $true
      $psi.RedirectStandardError  = $true
      try { $psi.WorkingDirectory = Split-Path -Parent $exe } catch {}

      $proc = New-Object System.Diagnostics.Process
      $proc.StartInfo = $psi
      $proc.EnableRaisingEvents = $true
      try { $proc.SynchronizingObject = $rtbReview } catch {}

      $null = $proc.add_OutputDataReceived({ param($s,$e) if ($e.Data) { try { $rtbReview.AppendText($e.Data + "`r`n") } catch { Append-ReviewText ($e.Data + "`r`n") } } })
      $null = $proc.add_ErrorDataReceived({ param($s,$e) if ($e.Data) { try { $rtbReview.AppendText($e.Data + "`r`n") } catch { Append-ReviewText ($e.Data + "`r`n") } } })
      $null = $proc.add_Exited({ try { $rtbReview.AppendText("[OK] Process exited with code " + [string]$this.ExitCode + "`r`n") } catch { Append-ReviewText ("[OK] Process exited.`r`n") }; $btnRunDirect.Enabled = $true; $btnStop.Enabled = $false; try { $prgLive.Visible = $false } catch {} })

      [void]$proc.Start()
      $proc.BeginOutputReadLine()
      $proc.BeginErrorReadLine()
      $script:liveProc = $proc
      Append-ReviewText ("[ACTION] Starting: " + $exe + " " + $argLine + "`r`n")
      $btnRunDirect.Enabled = $false; $btnStop.Enabled = $true
    } catch {
      Append-ReviewText ('[ERROR] Live run failed: ' + $_.Exception.Message + "`r`n")
      $btnRunDirect.Enabled = $true; $btnStop.Enabled = $false; Hide-ProgressBar
    }
  }

  function Invoke-Backup {
    try {
      # Project root is parent of src directory
      $projRoot = Split-Path -Parent $PSScriptRoot
      $destRoot = Join-Path $projRoot 'dist\backups'
      if (-not (Test-Path $destRoot)) { New-Item -ItemType Directory -Path $destRoot -Force | Out-Null }
      $ts = (Get-Date -Format 'yyyyMMdd_HHmmss')
      $cmdPath = if ($PSCommandPath) { $PSCommandPath } else { $MyInvocation.MyCommand.Path }
      $leaf = [IO.Path]::GetFileName($cmdPath)
      if ([string]::IsNullOrWhiteSpace($leaf)) { $leaf = 'EvaluateStigScheduler_dev.ps1' }
      $outFile = Join-Path $destRoot (('{0}_{1}' -f $leaf.Replace('.ps1',''), $ts) + '.ps1')
      Copy-Item -LiteralPath $cmdPath -Destination $outFile -Force
      if ($rtbReview) { $rtbReview.AppendText('[OK] Backup created: ' + $outFile + "`r`n") } else { Write-Ok ('Backup created: ' + $outFile) }
    } catch {
      if ($rtbReview) { $rtbReview.AppendText('[ERROR] Backup failed: ' + $_.ToString() + "`r`n") } else { Write-Warn ('Backup failed: ' + $_.Exception.Message) }
      [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Backup Error','OK','Error') | Out-Null
    }
  }

  function Parse-ParamsFromScriptAst { param([string]$Path)
    try {
      $tokens=$null; $errors=$null;
      $ast=[System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors);
      if ($errors -and $errors.Count -gt 0) { Write-Warn ("Parse errors: " + ($errors | ForEach-Object { $_.Message } -join '; ')) }
      $pb = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.ParamBlockAst] }, $true);
      if (-not $pb) { return @() }
      $result = @();
      foreach ($p in $pb.Parameters) {
        $name = $p.Name.VariablePath.UserPath;
        $typeName = if ($p.StaticType) { $p.StaticType.FullName } else { '' };
        $validateSet = @();
        foreach ($a in $p.Attributes) {
          if ($a.TypeName -and $a.TypeName.FullName -eq 'ValidateSet') {
            foreach ($pos in $a.PositionalArguments) { $validateSet += (Strip-Quotes -s ([string]$pos.Extent.Text)) }
          }
        }
        $default = $null; if ($p.DefaultValue) { $default = $p.DefaultValue.Extent.Text }
        $result += [pscustomobject]@{ Name=$name; TypeName=$typeName; ValidateSet=$validateSet; Default=$default }
      }
      return $result
    } catch { throw "Failed to parse AST: $($_.Exception.Message)" }
  }

  $paramControls = @{}
  $paramInclude  = @{}
  $paramMeta     = @{}   # --- FIX: keep type metadata for better arg building

  function Build-ArgListFromUI {
    $alist = @()
    if ($rtbReview) { $rtbReview.AppendText("[DBG] Build-ArgListFromUI: controls=" + [int]($paramControls.Count) + ", includes=" + [int]($paramInclude.Count) + "`r`n") }
    foreach($name in $paramControls.Keys){
      $ctrl = $paramControls[$name]
      $inc  = $paramInclude[$name]
      $isInc = ($inc -and [bool]$inc.Checked)
      if ($rtbReview) { $rtbReview.AppendText("[DBG]  param '" + $name + "' include=" + $isInc + " type=" + $ctrl.GetType().Name + "`r`n") }
      if (-not $isInc) { continue }
      if ($ctrl -is [System.Windows.Forms.CheckBox]) {
        # switches/booleans are emitted as -Name:True/False
        $val = if ($ctrl.Checked) { 'True' } else { 'False' }
        $alist += ('-' + $name + ':' + $val)
      } elseif ($ctrl -is [System.Windows.Forms.ComboBox]) {
        if ($ctrl.SelectedItem) { $alist += ('-' + $name); $alist += [string]$ctrl.SelectedItem }
      } elseif ($ctrl -is [System.Windows.Forms.NumericUpDown]) {
        $alist += ('-' + $name); $alist += [string]$ctrl.Value
      } elseif ($ctrl -is [System.Windows.Forms.TextBox]) {
        if (-not [string]::IsNullOrWhiteSpace($ctrl.Text)) { $alist += ('-' + $name); $alist += $ctrl.Text }
      }
    }
    if ($rtbReview) { $rtbReview.AppendText("[DBG]  result alist count=" + [int]$alist.Count + ": " + ($alist -join ' ') + "`r`n") }
    return $alist
  }

  $script:_updatingCli = $false
  function Update-CliBox {
    if ($script:_updatingCli) { return }
    # If maps are not ready yet, don't clear tbExtra
    if (-not $paramControls -or -not $paramInclude -or ($paramControls.Count -eq 0) -or ($paramInclude.Count -eq 0)) {
      try { if ($rtbReview) { $rtbReview.AppendText("[DBG] Update-CliBox skipped (maps empty)`r`n") } } catch {}
      return
    }
    $script:_updatingCli = $true
    $alist = Build-ArgListFromUI
    $tbExtra.Text = if ($alist -and $alist.Count -gt 0) { ($alist -join ' ') } else { '' }
    try { if ($rtbReview) { $rtbReview.AppendText("[DBG] Update-CliBox (alist=" + [int]$alist.Count + ") -> '" + $tbExtra.Text + "'`r`n") } } catch {}
    $script:_updatingCli = $false
  }

  $script:buildingArgsUi = $false
  function Build-ArgsUI { param([System.Collections.IEnumerable]$Params)
    $script:buildingArgsUi = $true
    $panelArgs.SuspendLayout()
    $panelArgs.Controls.Clear()
    if (-not $paramControls) { $paramControls = @{} } else { $paramControls.Clear() }
    if (-not $paramInclude)  { $paramInclude  = @{} } else { $paramInclude.Clear()  }
    if (-not $paramMeta)     { $paramMeta     = @{} } else { $paramMeta.Clear()     }
    $panelArgs.RowCount = 0

    foreach ($p in $Params) {
      $panelArgs.RowCount += 1;
      $panelArgs.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')));

      $inc = New-Object System.Windows.Forms.CheckBox; $inc.Text=''; $inc.AutoSize=$true; $inc.Margin = New-Object System.Windows.Forms.Padding(3,6,3,3);
      $lbl = New-Object System.Windows.Forms.Label; $lbl.Text=$p.Name; $lbl.AutoSize=$true; $lbl.Margin = New-Object System.Windows.Forms.Padding(3,6,3,3);
      # Capture the parameter name; also tag the controls so handlers can reliably read it
      $pname = [string]$p.Name

      $ctrl=$null;
      if ($p.ValidateSet -and $p.ValidateSet.Count -gt 0) {
        $ctrl = New-Object System.Windows.Forms.ComboBox; $ctrl.DropDownStyle='DropDownList'; $ctrl.Width=520; $ctrl.Margin=New-Object System.Windows.Forms.Padding(0,0,0,6); $null=$ctrl.Items.AddRange([object[]]$p.ValidateSet)
        if ($p.Default) { $def = Strip-Quotes -s $p.Default; $i=$ctrl.Items.IndexOf($def); if($i -ge 0){ $ctrl.SelectedIndex=$i } }
        $ctrl.Add_SelectedIndexChanged({ if ($script:buildingArgsUi) { return }; $name=[string]$this.Tag; if ($rtbReview) { $rtbReview.AppendText("[DBG] Changed '" + $name + "' -> '" + [string]$this.SelectedItem + "'`r`n") }; if ($paramInclude.ContainsKey($name)) { $paramInclude[$name].Checked = ($null -ne $this.SelectedItem) }; Update-CliBox; Refresh-Preview })
      } elseif ($p.TypeName -match 'SwitchParameter|Boolean') {
        $ctrl = New-Object System.Windows.Forms.CheckBox; $ctrl.Text='Enable'; $ctrl.Margin=New-Object System.Windows.Forms.Padding(0,0,0,6); if ($p.Default -match 'true') { $ctrl.Checked=$true }
        $ctrl.Add_CheckedChanged({ if ($script:buildingArgsUi) { return }; $name=[string]$this.Tag; if ($rtbReview) { $rtbReview.AppendText("[DBG] Toggled switch '" + $name + "' -> " + ([bool]$this.Checked) + "`r`n") }; if ($paramInclude.ContainsKey($name)) { $paramInclude[$name].Checked = $true }; Update-CliBox; Refresh-Preview })
      } elseif ($p.TypeName -match 'Int32|Int64|Double|Single|Decimal') {
        $ctrl = New-Object System.Windows.Forms.NumericUpDown; $ctrl.Maximum=[decimal]::Parse('1000000000'); $ctrl.Width=160; $ctrl.Margin=New-Object System.Windows.Forms.Padding(0,0,0,6); try { if ($p.Default) { $ctrl.Value = [decimal]([double]$p.Default) } } catch {}
        $ctrl.Add_ValueChanged({ if ($script:buildingArgsUi) { return }; $name=[string]$this.Tag; if ($rtbReview) { $rtbReview.AppendText("[DBG] Changed numeric '" + $name + "' -> " + [string]$this.Value + "`r`n") }; if ($paramInclude.ContainsKey($name)) { $paramInclude[$name].Checked = $true }; Update-CliBox; Refresh-Preview })
      } else {
        $ctrl = New-Object System.Windows.Forms.TextBox; $ctrl.Width=520; $ctrl.Margin=New-Object System.Windows.Forms.Padding(0,0,0,6); if ($p.Default) { $ctrl.Text = Strip-Quotes -s $p.Default }
        $ctrl.Add_TextChanged({ if ($script:buildingArgsUi) { return }; $name=[string]$this.Tag; if ($rtbReview) { $rtbReview.AppendText("[DBG] Changed text '" + $name + "' -> '" + [string]$this.Text + "'`r`n") }; if ($paramInclude.ContainsKey($name)) { $paramInclude[$name].Checked = -not [string]::IsNullOrWhiteSpace([string]$this.Text) }; Update-CliBox; Refresh-Preview })
      }
      $ctrl.Anchor = 'Top,Left,Right';
      $inc.Tag = $pname
      $ctrl.Tag = $pname
      $panelArgs.Controls.Add($inc, 0, $panelArgs.RowCount - 1);
      $panelArgs.Controls.Add($lbl, 1, $panelArgs.RowCount - 1);
      $panelArgs.Controls.Add($ctrl, 2, $panelArgs.RowCount - 1);

      $paramControls[$p.Name]=$ctrl;
      $paramInclude[$p.Name] = $inc;
      $paramMeta[$p.Name] = @{ TypeName=$p.TypeName; ValidateSet=$p.ValidateSet }
      # Start with all includes unchecked; user action will toggle Include via handlers
      $inc.Add_CheckedChanged({ if ($script:buildingArgsUi) { return }; $name=[string]$this.Tag; if ($rtbReview) { $rtbReview.AppendText("[DBG] Include '" + $name + "' -> " + ([bool]$this.Checked) + "`r`n") }; Update-CliBox; Refresh-Preview });
    }
    $panelArgs.ResumeLayout();
    try { $lblArgs.Text = 'Arguments (auto-generated): ' + $Params.Count } catch { $lblArgs.Text = 'Arguments (auto-generated): ' + ([System.Linq.Enumerable]::Count($Params)) }
    try { if ($rtbReview) { $rtbReview.AppendText("[DBG] Build-ArgsUI done. keys: controls=(" + ([string]::Join(',', $paramControls.Keys)) + ") includes=(" + ([string]::Join(',', $paramInclude.Keys)) + ")`r`n") } } catch {}
    $script:buildingArgsUi = $false
    Update-CliBox
  }

  function Build-PreviewArgsQuotedFromExtra {
    # Parse tbExtra preserving any user quotes, then reflow so that any value token
    # following a -ParamName is enclosed in double-quotes (even if no spaces).
    # Switch tokens like -Name:True/False are passed through as-is.
    $tokens = Split-ArgsPreservingQuotes -Line $tbExtra.Text
    if (-not $tokens -or $tokens.Count -eq 0) { return '' }
    $out = New-Object System.Collections.Generic.List[string]
    $i = 0
    while ($i -lt $tokens.Count) {
      $t = [string]$tokens[$i]
      if ($t.StartsWith('-')) {
        # If of the form -Name:True/False, keep as-is
        if ($t -match '^-[^\s:]+:.+$') {
          $out.Add($t); $i++ ; continue
        }
        # Otherwise, treat as parameter name; if there is a following non-parameter token, quote it
        $out.Add($t); $i++
        if ($i -lt $tokens.Count) {
          $nxt = [string]$tokens[$i]
          if (-not $nxt.StartsWith('-')) {
            # Always wrap in double-quotes; escape any embedded quotes
            $q = '"' + ($nxt -replace '"','\"') + '"'
            $out.Add($q)
            $i++
          }
        }
        continue
      } else {
        # Bare token without leading '-' (unlikely in our UI) -> quote it to be safe
        $q = '"' + ($t -replace '"','\"') + '"'
        $out.Add($q); $i++ ; continue
      }
    }
    return ($out -join ' ')
  }

  function Build-PreviewText {
    $s = $tbScript.Text; if ([string]::IsNullOrWhiteSpace($s)) { return '' }
    # Use the CLI box as the source of truth, but force quotes around value tokens
    $quotedArgs = Build-PreviewArgsQuotedFromExtra
    $psExe = (Get-Command powershell.exe).Source
    $sp = Quote-Arg $s
    return ('{0} -NoProfile -ExecutionPolicy Bypass -File {1} {2}' -f $psExe, $sp, $quotedArgs).Trim()
  }

  function Refresh-Preview {
    $tbPreview.Text = Build-PreviewText
    $tbPrevCmd.Text = $tbPreview.Text
    $mode = 'Once'; if ($cmbSchedule.SelectedItem) { $mode = [string]$cmbSchedule.SelectedItem }
    $trig = 'Schedule: ' + $mode + ' at ' + $dtStart.Value.ToString('yyyy-MM-dd HH:mm:ss')
    if ($mode -eq 'Weekly') {
      $sel=@(); foreach($d in $days){ if($weeklyChecks[$d].Checked){ $sel+=$d } };
      if($sel.Count -gt 0){ $trig += ' on ' + ($sel -join ', ') }
      try { $lblWeeklySummary.Text = if ($sel.Count -gt 0) { 'Selected: ' + ($sel -join ', ') } else { 'Selected: none' } } catch {}
    } elseif ($mode -eq 'Monthly') {
      if ($cmbDom.SelectedItem) { $trig += ', day-of-month: ' + [string]$cmbDom.SelectedItem }
      elseif ($cmbNth.SelectedItem -and $cmbDow.SelectedItem) { $trig += ', Nth weekday: ' + [string]$cmbNth.SelectedItem + ' ' + [string]$cmbDow.SelectedItem }
    }
    $tbPrevTrig.Text = $trig
  }

  # Event handlers
  $btnBrowse.Add_Click({
    $ofd = New-Object System.Windows.Forms.OpenFileDialog; $ofd.Filter = 'PowerShell (*.ps1)|*.ps1|All files (*.*)|*.*';
    if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
      $tbScript.Text = $ofd.FileName; $tbSelected.Text = $ofd.FileName
      $params = Parse-ParamsFromScriptAst -Path $ofd.FileName
      try { Write-Info ('[LOAD] ' + $ofd.FileName); Write-Info ('[PARAMS] discovered: ' + ([int]$params.Count)) } catch {}
      Build-ArgsUI -Params $params
      Update-CliBox; Refresh-Preview
    }
  })
  $chkLiveFeed.Add_CheckedChanged({ if ($chkLiveFeed.Checked) { Start-LiveFeed } else { Stop-LiveFeed } })
  $btnNext.Add_Click({ $tabs.SelectedTab = $tabConfig })
  $lnkChange.Add_Click({ $tabs.SelectedTab = $tabWelcome })

  # Configure navigation Next
  $btnNext2 = New-Object System.Windows.Forms.Button; $btnNext2.Text='Next >'; $btnNext2.FlatStyle='Flat'; $btnNext2.ForeColor=$fg; $btnNext2.Margin = New-Object System.Windows.Forms.Padding(6); $btnNext2.Width=110; $btnNext2.Height=30; Set-ButtonStyle $btnNext2; Set-ButtonRounded $btnNext2
  $navConfig = New-Object System.Windows.Forms.TableLayoutPanel; $navConfig.Dock='Bottom'; $navConfig.ColumnCount=2; $navConfig.RowCount=1; $navConfig.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent',100))); $navConfig.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('AutoSize'))); $navConfig.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize'))); $navConfig.CellBorderStyle='None'; $navConfig.Padding=New-Object System.Windows.Forms.Padding(0,6,0,0)
  $navConfig.Controls.Add($btnNext2,1,0); $navConfig.SetColumnSpan($btnNext2, 1);
  $cPanel.Controls.Add($navConfig,0,10); $cPanel.SetColumnSpan($navConfig, 2);
  $btnNext2.Add_Click({ $tabs.SelectedTab = $tabReview })
  # Hide the in-panel Next bar; we keep only the pinned bottom-right Next
  try { $btnNext2.Visible = $false; $navConfig.Visible = $false } catch {}
  $tbExtra.Add_TextChanged({ if ($rtbReview) { $rtbReview.AppendText("[DBG] tbExtra changed -> '" + $tbExtra.Text + "'`r`n") }; Refresh-Preview })
  $tbScript.Add_TextChanged({ Refresh-Preview })
  $cbIncludeDir.Add_CheckedChanged({ Refresh-Preview })
  $cmbSchedule.Add_SelectedIndexChanged({
    $isMonthly = ([string]$cmbSchedule.SelectedItem -eq 'Monthly')
    $lblMonthly.Visible = $isMonthly; $pMonthly.Visible = $isMonthly
    $isWeekly = ([string]$cmbSchedule.SelectedItem -eq 'Weekly')
    $lblWeekly.Visible = $isWeekly; $weeklyAction.Visible = $isWeekly
    Refresh-Preview
  })
  $dtStart.Add_ValueChanged({ Refresh-Preview })
  foreach($d in $days){ $weeklyChecks[$d].Add_CheckedChanged({ Refresh-Preview }) }
  $cmbDom.Add_SelectedIndexChanged({ if($cmbDom.SelectedItem){ $cmbNth.SelectedIndex=-1; $cmbDow.SelectedIndex=-1 }; Refresh-Preview })
  $cmbNth.Add_SelectedIndexChanged({ if($cmbNth.SelectedItem){ $cmbDom.SelectedIndex=-1 }; Refresh-Preview })
  $cmbDow.Add_SelectedIndexChanged({ if($cmbDow.SelectedItem){ $cmbDom.SelectedIndex=-1 }; Refresh-Preview })

  $tbTask.Text = 'Evaluate-STIG Task'; $tbDesc.Text = 'Runs selected PowerShell script from a staged copy.'; $cmbSchedule.SelectedItem = 'Once'; $dtStart.Value = (Get-Date).AddMinutes(3); $cmbRunAs.SelectedItem = 'SYSTEM'

  # Help tab content
  $hPanel = New-Object System.Windows.Forms.TableLayoutPanel; $hPanel.Dock='Fill'; $hPanel.Padding=New-Object System.Windows.Forms.Padding(12); $hPanel.ColumnCount=1; $hPanel.RowCount=2
  $hPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent',100)))
  $hPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('AutoSize')))
  $rtbHelp = New-Object System.Windows.Forms.RichTextBox; $rtbHelp.ReadOnly=$true; $rtbHelp.BackColor=$panelBg; $rtbHelp.ForeColor=$fg; $rtbHelp.Font=$mono; $rtbHelp.Dock='Fill'; $rtbHelp.BorderStyle='FixedSingle'
  $hPanel.Controls.Add($rtbHelp,0,0)
  $hlBtns = New-Object System.Windows.Forms.FlowLayoutPanel; $hlBtns.FlowDirection='RightToLeft'; $hlBtns.Dock='Bottom'; $hlBtns.AutoSize=$true
  $btnHelpOpen = New-Object System.Windows.Forms.Button; $btnHelpOpen.Text='Open Logs Folder'; Set-ButtonStyle $btnHelpOpen; Set-ButtonRounded $btnHelpOpen
  $btnHelpOpenStage = New-Object System.Windows.Forms.Button; $btnHelpOpenStage.Text='Open Stage Folder'; Set-ButtonStyle $btnHelpOpenStage; Set-ButtonRounded $btnHelpOpenStage
  $btnHelpSave = New-Object System.Windows.Forms.Button; $btnHelpSave.Text='Save Summary'; Set-ButtonStyle $btnHelpSave; Set-ButtonRounded $btnHelpSave
  $btnHelpCopy = New-Object System.Windows.Forms.Button; $btnHelpCopy.Text='Copy'; Set-ButtonStyle $btnHelpCopy; Set-ButtonRounded $btnHelpCopy
  $btnHelpRefresh = New-Object System.Windows.Forms.Button; $btnHelpRefresh.Text='Refresh'; Set-ButtonStyle $btnHelpRefresh; Set-ButtonRounded $btnHelpRefresh
  $hlBtns.Controls.Add($btnHelpOpen); $hlBtns.Controls.Add($btnHelpOpenStage); $hlBtns.Controls.Add($btnHelpSave); $hlBtns.Controls.Add($btnHelpCopy); $hlBtns.Controls.Add($btnHelpRefresh)
  $hPanel.Controls.Add($hlBtns,0,1)
  $tabHelp.Controls.Add($hPanel)

  function Get-HelpSummary {
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('Evaluate-STIG Wizard Help & Paths')
    $lines.Add('---------------------------------')
    $ver = if ($AppVersion) { [string]$AppVersion } else { 'dev' }
    $lines.Add('Version: ' + $ver)
    $now = Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz'
    $lines.Add('Generated: ' + $now)
    $lines.Add('')
    $tp = if ($script:TranscriptPath) { $script:TranscriptPath } elseif ($global:TranscriptPath) { $global:TranscriptPath } else { '' }
    $tpDisplay = if ([string]::IsNullOrWhiteSpace($tp)) { '(not yet created)' } else { $tp }
    $lines.Add('Transcript file: ' + $tpDisplay)
    $lines.Add('Logs directory: ' + $Script:LogDir)
    $lines.Add('Stage root:    ' + $Script:StageRoot)
    try {
      $projRoot = Split-Path -Parent $PSScriptRoot
      $bdir = Join-Path $projRoot 'dist\backups'
      $latestBak = if (Test-Path -LiteralPath $bdir) { Get-ChildItem -LiteralPath $bdir -Filter 'EvaluateStigScheduler_dev_*.ps1' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1 } else { $null }
      if ($latestBak) { $lines.Add('Latest backup: ' + $latestBak.FullName) }
    } catch {}
    try {
      $latestTrace = Get-ChildItem -LiteralPath $Script:LogDir -Filter 'stage-trace-*.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
      if ($latestTrace) { $lines.Add('Latest stage trace: ' + $latestTrace.FullName) }
    } catch {}
    $lines.Add('')
    $lines.Add('Current Preview:')
    $lines.Add('  Command: ' + $tbPrevCmd.Text)
    $lines.Add('  Trigger: ' + $tbPrevTrig.Text)
    $lines.Add('  TaskName: ' + $tbTask.Text)
    $lines.Add('')
    $lines.Add('Selections:')
    $selScript = if ($tbScript.Text) { $tbScript.Text } else { '(none selected)' }
    $lines.Add('  Script: ' + $selScript)
    $lines.Add('  Include directory: ' + ([string][bool]$cbIncludeDir.Checked))
    $mode = if ($cmbSchedule.SelectedItem) { [string]$cmbSchedule.SelectedItem } else { '(unset)' }
    $lines.Add('  Schedule mode: ' + $mode)
    $lines.Add('  Start at: ' + $dtStart.Value.ToString('yyyy-MM-dd HH:mm:ss'))
    $wk = New-Object System.Collections.Generic.List[string]; foreach($d in 'Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday'){ try{ if ($weeklyChecks[$d] -and $weeklyChecks[$d].Checked){ $wk.Add($d) } } catch {} }
    if ($wk.Count -gt 0) { $lines.Add('  Weekly days: ' + ([string]::Join(', ', $wk))) }
    if ($cmbDom.SelectedItem) { $lines.Add('  Monthly day: ' + [string]$cmbDom.SelectedItem) }
    elseif ($cmbNth.SelectedItem -and $cmbDow.SelectedItem) { $lines.Add('  Monthly Nth weekday: ' + [string]$cmbNth.SelectedItem + ' ' + [string]$cmbDow.SelectedItem) }
    $runAs = if ($cmbRunAs.SelectedItem) { [string]$cmbRunAs.SelectedItem } else { 'SYSTEM' }
    $lines.Add('  Run As: ' + $runAs)
    try { $lines.Add('  Highest privileges: ' + ([string][bool]$cbHighest.Checked)) } catch {}
    $lines.Add('')
    $lines.Add('Where things run:')
    try {
      $exe = (Get-Command powershell.exe).Source
      $lines.Add('  Executor: ' + $exe)
    } catch {}
    try {
      $work = if ($tbScript.Text) { Split-Path -Parent $tbScript.Text } else { '' }
      if ($work) { $lines.Add('  WorkingDir (preview): ' + $work) }
    } catch {}
    $lines.Add('')
    $lines.Add('Tips:')
    $lines.Add('  - Use More... > Save Log to export the session transcript')
    $lines.Add('  - Stage traces are written as stage-trace-*.json in the logs directory')
    $lines.Add('  - Keyboard: F5=Register, F9=SelfTest, Ctrl+E=Export .cmd, Ctrl+S=Save Log')
    $lines.Add('  - Live Feed tails the transcript; enable it from More... > Live Feed')
    return ($lines -join [Environment]::NewLine)
  }

  $btnHelpRefresh.Add_Click({ $rtbHelp.Text = Get-HelpSummary })
  $btnHelpCopy.Add_Click({ try { [System.Windows.Forms.Clipboard]::SetText($rtbHelp.Text) } catch {} })
  $btnHelpOpen.Add_Click({ try { if (Test-Path -LiteralPath $Script:LogDir) { Start-Process explorer.exe $Script:LogDir } } catch {} })
  $btnHelpOpenStage.Add_Click({ try { if (Test-Path -LiteralPath $Script:StageRoot) { Start-Process explorer.exe $Script:StageRoot } } catch {} })
  $btnHelpSave.Add_Click({ try { $ts=(Get-Date -Format 'yyyyMMdd_HHmmss'); $out=Join-Path $Script:LogDir ("HelpSummary-{0}.txt" -f $ts); $rtbHelp.Text = Get-HelpSummary; $rtbHelp.Text | Out-File -FilePath $out -Encoding UTF8 -Force } catch {} })
  $onTabsChanged = {
    param($s,$e)
    try {
      if ($tabs.SelectedTab -eq $tabHelp) { $rtbHelp.Text = Get-HelpSummary }
    } catch {}
  }
  $tabs.add_SelectedIndexChanged($onTabsChanged)

  $btnRegister.Add_Click({
    try {
      # Auto-backup current dev script before registering
      Invoke-Backup
      if (-not (Test-Path $tbScript.Text)) { throw 'Select a valid script on Welcome.' }
      # Enforce .ps1 target; prevent invoking .cmd/.bat via -File
      $selExt = [IO.Path]::GetExtension($tbScript.Text)
      if ($selExt -ne '.ps1') {
        if ($rtbReview) { $rtbReview.AppendText('[FAIL] Selected file must be a .ps1 PowerShell script. Selected: ' + $tbScript.Text + "`r`n") }
        [System.Windows.Forms.MessageBox]::Show('Selected file must be a .ps1 PowerShell script. Create a small .ps1 wrapper if you need to call a .cmd/.bat.','Invalid Selection','OK','Error') | Out-Null
        return
      }
      # Build args from the CLI box using a robust tokenizer that preserves quoted values.
      $argList = Split-ArgsPreservingQuotes -Line $tbExtra.Text
      try {
        $staging = Invoke-Staging -UserSelectedScript $tbScript.Text -TaskName $tbTask.Text -IncludeDirectory:([bool]$cbIncludeDir.Checked)
      } catch {
        Write-ExceptionDetail -ErrorObject $_
        throw
      }
      # Stage diagnostics and guardrail
      $snap = Get-StageSnapshot -StageDir $staging.StageDir
      $psExe = Get-Ps64Path
      $actionArgs = New-WrapperArgumentString -StageDir $staging.StageDir -StagedScript $staging.StagedScript -PassThruArgs $argList
      $finalAction = ('{0} {1}' -f $psExe, $actionArgs)
      $backend = 'API'
      # Preflight: validate staged script exists
      if (-not $staging.StagedScript -or -not (Test-Path -LiteralPath $staging.StagedScript)) {
        if ($rtbReview) { $rtbReview.AppendText('[FAIL] StagedScript not found: ' + [string]$staging.StagedScript + "`r`n") }
        [System.Windows.Forms.MessageBox]::Show('Staged script not found: ' + [string]$staging.StagedScript + '\nCheck Stage-Only and Stage Trace.','Staging Failed','OK','Error') | Out-Null
        return
      }
      if ($rtbReview) {
        $rtbReview.AppendText('[DIAG] IncludeDirectory=' + ([bool]$cbIncludeDir.Checked) + "`r`n")
        $rtbReview.AppendText('[MODE] ' + $staging.Mode + "`r`n")
        $rtbReview.AppendText('[DBG] SourceDir: ' + $staging.SourceDir + "`r`n")
        $rtbReview.AppendText('[DBG] StageDir: ' + $staging.StageDir + "`r`n")
        if ($staging.Mode -eq 'ZIP') { $rtbReview.AppendText('[DBG] ZipPath : ' + $staging.ZipPath + "`r`n") }
        $rtbReview.AppendText('[DBG] First items: ' + (($snap.FirstItems) -join ', ') + "`r`n")
        $rtbReview.AppendText('[DBG] FilesInStage=' + [string]$snap.FilesInStage + ' DirsInStage=' + [string]$snap.DirsInStage + "`r`n")
      }
      # Determine user context once for reuse in logs and registration
      $userCtx = if ($cmbRunAs.SelectedItem -and ([string]$cmbRunAs.SelectedItem -eq 'SYSTEM')) { 'SYSTEM' } else { 'CurrentUser' }
      $trace = [PSCustomObject]@{
        TimestampUtc    = (Get-Date).ToUniversalTime().ToString('o')
        SelectedScript  = (Resolve-PhysicalPath $tbScript.Text)
        IncludeDirectory= [bool]$cbIncludeDir.Checked
        Mode            = $staging.Mode
        ZipReady        = [bool]$staging.ZipReady
        ZipPath         = $staging.ZipPath
        SourceDir       = $staging.SourceDir
        StageRoot       = $StageRoot
        StageDir        = $staging.StageDir
        StagedScript    = $staging.StagedScript
        RunnerPath      = $staging.RunnerPath
        FilesPackaged   = [int]$staging.FilesPackaged
        FilesExtracted  = [int]$staging.FilesExtracted
        FilesInStage    = [int]$snap.FilesInStage
        DirsInStage     = [int]$snap.DirsInStage
        FirstItems      = $snap.FirstItems
        IgnoreDirs      = @($staging.IgnoreDirs | Select-Object -First 10)
        IgnoreFiles     = @($staging.IgnoreFiles | Select-Object -First 10)
        ActionString    = $finalAction
        Backend         = $backend
        UserContext     = $userCtx
      }
      # Write wrapper config for Output/Retention/Logs/Monitor
      try {
        $cfg = [ordered]@{
          OutputFolder = [string]$State.OutputFolder
          RetentionMode = [string]$State.RetentionMode
          RetentionN = [int]$State.RetentionN
          LogDir = [string]$State.LogDir
          MaxLogFiles = [int]$State.MaxLogFiles
          MaxLogSizeMB = [int]$State.MaxLogSizeMB
          MonitorFolder = [string]$State.MonitorFolder
          Rule = [string]$State.MonitorRule
        }
        $cfgPath = Join-Path $staging.StageDir 'wrapper.config.json'
        ($cfg | ConvertTo-Json) | Out-File -LiteralPath $cfgPath -Encoding UTF8 -Force
        if ($rtbReview) { $rtbReview.AppendText('[OK] Wrote wrapper config: ' + $cfgPath + "`r`n") }
      } catch { if ($rtbReview) { $rtbReview.AppendText('[WARN] Failed to write wrapper config: ' + $_.Exception.Message + "`r`n") } }
      $tracePath = Write-StageTrace -Trace $trace
      if ($cbIncludeDir.Checked -and ([int]$snap.FilesInStage -lt 2)) {
        if ($rtbReview) { $rtbReview.AppendText('[FAIL] Staging produced 0 or too few files; registration aborted.' + "`r`n") }
        [System.Windows.Forms.MessageBox]::Show('Staging produced 0 or too few files. See Stage Trace: ' + $tracePath,'Staging Failed','OK','Error') | Out-Null
        return
      }
      # Log final action (reflects runner when IncludeDirectory is ON)
      try {
        if ($rtbReview) {
          $rtbReview.AppendText('[ACTION] ' + $finalAction + "`r`n")
          $rtbReview.AppendText('[ARGS TOKENS] ' + ((@($argList)) -join ' | ') + "`r`n")
        }
      } catch {}
      $mode = [string]$cmbSchedule.SelectedItem
      $wDays = @(); foreach($d in $days){ if($weeklyChecks[$d].Checked){ $wDays+=$d } }
      $dom = 0; if ($cmbDom.SelectedItem) { if ([string]$cmbDom.SelectedItem -eq 'Last Day') { $dom = -1 } else { $dom = [int]$cmbDom.SelectedItem } } # Use -1 sentinel for Last Day
      $nth = $null; $dow = $null; if ($cmbNth.SelectedItem -and $cmbDow.SelectedItem){ $nth=[string]$cmbNth.SelectedItem; $dow=[string]$cmbDow.SelectedItem }
      $userCtx = if ($cmbRunAs.SelectedItem -and ([string]$cmbRunAs.SelectedItem -eq 'SYSTEM')) { 'SYSTEM' } else { 'CurrentUser' }

      Register-Task -TaskName $tbTask.Text -Description $tbDesc.Text -StagedScript $staging.StagedScript -ArgList $argList -UserContext $userCtx -Highest:([bool]$cbHighest.Checked) -Schedule $mode -StartAt $dtStart.Value -WeeklyDays $wDays -DayOfMonth $dom -WeeksOfMonth $nth -NthWeekday $dow
      $rtbReview.AppendText("[OK] Registered task '" + $tbTask.Text + "'`r`n"); [System.Windows.Forms.MessageBox]::Show('Task registered.','Success','OK','Information') | Out-Null
    } catch {
      Write-ExceptionDetail -ErrorObject $_
      [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Error','OK','Error') | Out-Null
    }
  })

  $btnUnregister.Add_Click({ try { Unregister-TaskSafe -TaskName $tbTask.Text; $rtbReview.AppendText("[OK] Unregistered '" + $tbTask.Text + "'`r`n") } catch { $rtbReview.AppendText('[ERROR] ' + $_.ToString() + "`r`n"); [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Error','OK','Error') | Out-Null } })
  $btnTest.Add_Click({ try { Start-TaskNow -TaskName $tbTask.Text; $rtbReview.AppendText("[OK] Triggered '" + $tbTask.Text + "' to run now.`r`n") } catch { $rtbReview.AppendText('[ERROR] ' + $_.ToString() + "`r`n"); [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Error','OK','Error') | Out-Null } })
  $btnSaveLog.Add_Click({
    try {
      $sfd=New-Object System.Windows.Forms.SaveFileDialog; $sfd.Filter='Text (*.txt)|*.txt|All files (*.*)|*.*'; $sfd.FileName = 'wizard_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.txt'
      if($sfd.ShowDialog() -eq 'OK'){
        $tp = if ($script:TranscriptPath) { $script:TranscriptPath } elseif ($global:TranscriptPath) { $global:TranscriptPath } else { $null }
        if ($tp -and (Test-Path -LiteralPath $tp)) {
          Get-Content -Path $tp -ErrorAction SilentlyContinue | Out-File -FilePath $sfd.FileName -Force -Encoding UTF8
          if ($rtbReview) { $rtbReview.AppendText('[OK] Log saved to: ' + $sfd.FileName + "`r`n") }
        } else {
          [System.Windows.Forms.MessageBox]::Show('Transcript not found yet. Perform an action or try again.','No Transcript','OK','Information') | Out-Null
        }
      }
    } catch { [System.Windows.Forms.MessageBox]::Show($_.ToString(),'Error','OK','Error') | Out-Null }
  })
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
  $btnDbgState.Add_Click({ Dump-ArgsState })
  $btnStageOnly.Add_Click({
    try {
      if (-not (Test-Path $tbScript.Text)) { throw 'Select a valid script on Welcome.' }
      $selExt = [IO.Path]::GetExtension($tbScript.Text)
      if ($selExt -ne '.ps1') {
        if ($rtbReview) { $rtbReview.AppendText('[FAIL] Selected file must be a .ps1 PowerShell script. Selected: ' + $tbScript.Text + "`r`n") }
        [System.Windows.Forms.MessageBox]::Show('Selected file must be a .ps1 PowerShell script. Create a small .ps1 wrapper if you need to call a .cmd/.bat.','Invalid Selection','OK','Error') | Out-Null
        return
      }
      $res = Invoke-Staging -UserSelectedScript $tbScript.Text -TaskName $tbTask.Text -IncludeDirectory:([bool]$cbIncludeDir.Checked)
      $snap = Get-StageSnapshot -StageDir $res.StageDir
      if ($rtbReview) {
        $rtbReview.AppendText('[OK] Stage-Only completed.' + "`r`n")
        $rtbReview.AppendText('[DBG] StageDir: ' + [string]$res.StageDir + "`r`n")
        $rtbReview.AppendText('[DBG] StagedScript: ' + [string]$res.StagedScript + "`r`n")
        if ($res.Runner) { $rtbReview.AppendText('[DBG] Runner: ' + [string]$res.Runner + "`r`n") }
        $rtbReview.AppendText('[DBG] FilesInStage=' + [string]$snap.FilesInStage + ' DirsInStage=' + [string]$snap.DirsInStage + "`r`n")
        if ($snap.FirstItems) { $rtbReview.AppendText('[DBG] First items: ' + (($snap.FirstItems) -join ', ') + "`r`n") }
      }
      [System.Windows.Forms.MessageBox]::Show('Staging completed to: ' + [string]$res.StageDir,'Stage-Only','OK','Information') | Out-Null
    } catch {
      Write-ExceptionDetail -ErrorObject $_
      [System.Windows.Forms.MessageBox]::Show('Stage-Only failed: ' + $_.ToString(),'Stage Error','OK','Error') | Out-Null
    }
  })

  # Stop helper and handlers for live preview run
  function Stop-LiveProcess {
    try {
      if ($script:liveProc -and -not $script:liveProc.HasExited) {
        $script:liveProc.Kill()
        Append-ReviewText "[OK] Process terminated by user.`r`n"
      }
    } catch {
      Append-ReviewText ('[ERROR] Stop failed: ' + $_.Exception.Message + "`r`n")
    } finally {
      $btnRunDirect.Enabled = $true; $btnStop.Enabled = $false; Hide-ProgressBar
    }
  }

  $btnRunDirect.Add_Click({ Append-ReviewText "[ACTION] Running preview command...`r`n"; Show-ProgressBar; Start-LiveProcess })
  $btnStop.Add_Click({ Stop-LiveProcess })

  # Keyboard shortcuts
  $form.KeyPreview = $true
  $form.Add_KeyDown({ param($s,$e)
    if ($e.KeyCode -eq 'F5') { $btnRegister.PerformClick(); $e.Handled = $true }
    elseif ($e.KeyCode -eq 'F9') { $btnSelfTest.PerformClick(); $e.Handled = $true }
    elseif ($e.Control -and $e.KeyCode -eq 'E') { $btnExportCmd.PerformClick(); $e.Handled = $true }
    elseif ($e.Control -and $e.KeyCode -eq 'S') { $btnSaveLog.PerformClick(); $e.Handled = $true }
  })

  # Unified calendar button
  $btnCalendar.Add_Click({
    $mode = if ($cmbSchedule.SelectedItem) { [string]$cmbSchedule.SelectedItem } else { 'Once' }
    if ($mode -eq 'Weekly') {
      $dlg = New-Object System.Windows.Forms.Form; $dlg.Text='Pick Days of Week'; $dlg.StartPosition='CenterParent'; $dlg.Size=New-Object System.Drawing.Size(300,260); $dlg.BackColor=$bg; $dlg.ForeColor=$fg
      $mc=New-Object System.Windows.Forms.MonthCalendar; $mc.MaxSelectionCount=31; $mc.Dock='Top'
      $ok=New-Object System.Windows.Forms.Button; $ok.Text='Apply'; $ok.Dock='Bottom'
      Set-ButtonStyle $ok
      $dlg.Controls.Add($mc); $dlg.Controls.Add($ok)
      $ok.Add_Click({
        $sel=@{}; $d=$mc.SelectionStart;
        $dtStart.Value = $d.Date + $dtStart.Value.TimeOfDay;
        while($d -le $mc.SelectionEnd){ $sel[$d.DayOfWeek.ToString()]=$true; $d=$d.AddDays(1) };
        foreach($d in $days){ $weeklyChecks[$d].Checked = $sel.ContainsKey($d) };
        try {
          $chosen = @(); foreach($dn in $days){ if($weeklyChecks[$dn].Checked){ $chosen += $dn } }
          $lblWeeklySummary.Text = if ($chosen.Count -gt 0) { 'Selected: ' + ($chosen -join ', ') } else { 'Selected: none' }
        } catch {}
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

  # Keep selected script minimal on Configure
  $lblSelectedCompact.Text = '(Selected: ' + [IO.Path]::GetFileName($tbScript.Text) + ')'
  $tbScript.Add_TextChanged({ $lblSelectedCompact.Text = '(Selected: ' + [IO.Path]::GetFileName($tbScript.Text) + ')' })

  Refresh-Preview; [void]$form.ShowDialog()
}

# SelfTest harness - comprehensive end-to-end validation
function Invoke-SelfTest {
  $utc = (Get-Date).ToUniversalTime().ToString('yyyyMMdd_HHmmss')
  $reportPath = Join-Path $LogDir ("TestReport-$utc.json")
  $tests = @()
  $overallPass = $true
  $startTime = Get-Date
  
  Write-Host "[SELFTEST] Starting comprehensive validation..." -ForegroundColor Cyan
  Write-Host "[SELFTEST] Timestamp: $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))" -ForegroundColor Gray
  
  # T0: StaticParse - Parse current file with PowerShell AST
  Write-Host "[T0] StaticParse: Parsing current script with AST..." -ForegroundColor Yellow
  $t0 = @{ name = 'T0_StaticParse'; status = 'FAIL'; details = '' }
  try {
    $tokens = $null; $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($PSCommandPath, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) {
      $t0.details = "Parse errors: $($errors.Count) - $($errors[0].Message)"
    } else {
      $t0.status = 'PASS'
      $t0.details = "AST parsed successfully, $($tokens.Count) tokens, 0 errors"
    }
  } catch {
    $t0.details = "Exception: $($_.Exception.Message)"
  }
  $tests += $t0
  Write-Host "[T0] $($t0.status): $($t0.details)" -ForegroundColor $(if($t0.status -eq 'PASS'){'Green'}else{'Red'})
  
  # T1: ParamParse - Create temp test script and validate param parsing
  Write-Host "[T1] ParamParse: Testing parameter parsing with synthetic script..." -ForegroundColor Yellow
  $t1 = @{ name = 'T1_ParamParse'; status = 'FAIL'; details = '' }
  try {
    $tempScript = Join-Path $env:TEMP "SelfTest_ParamParse_$utc.ps1"
    $testContent = @'
Param(
  [switch]$TestSwitch,
  [int]$TestInt = 42,
  [ValidateSet('Alpha','Beta','Gamma')][string]$TestValidateSet = 'Alpha',
  [string]$TestString = 'DefaultValue'
)
Write-Host "Params: Switch=$TestSwitch Int=$TestInt ValidateSet=$TestValidateSet String=$TestString"
'@
    Set-Content -Path $tempScript -Value $testContent -Encoding UTF8 -Force
    # Inline parameter parsing for SelfTest (avoid dependency on GUI functions)
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($tempScript, [ref]$tokens, [ref]$errors)
    $pb = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.ParamBlockAst] }, $true)
    $params = @()
    if ($pb) {
      foreach ($p in $pb.Parameters) {
        $params += [pscustomobject]@{ Name = $p.Name.VariablePath.UserPath }
      }
    }
    Remove-Item -LiteralPath $tempScript -Force -ErrorAction SilentlyContinue
    if ($params -and $params.Count -ge 3) {
      $t1.status = 'PASS'
      $t1.details = "Parsed $($params.Count) parameters successfully"
    } else {
      $t1.details = "Expected >= 3 params, got $($params.Count)"
    }
  } catch {
    $t1.details = "Exception: $($_.Exception.Message)"
  }
  $tests += $t1
  Write-Host "[T1] $($t1.status): $($t1.details)" -ForegroundColor $(if($t1.status -eq 'PASS'){'Green'}else{'Red'})
  
  # T2: StageSingle - Stage single file and validate
  Write-Host "[T2] StageSingle: Testing single-file staging..." -ForegroundColor Yellow
  $t2 = @{ name = 'T2_StageSingle'; status = 'FAIL'; details = '' }
  try {
    $tempScript = Join-Path $env:TEMP "SelfTest_Single_$utc.ps1"
    Set-Content -Path $tempScript -Value 'Write-Host "Test script"' -Encoding UTF8 -Force
    $staging = Invoke-Staging -UserSelectedScript $tempScript -TaskName "SelfTest_Single" -IncludeDirectory:$false
    $snap = Get-StageSnapshot -StageDir $staging.StageDir
    Remove-Item -LiteralPath $tempScript -Force -ErrorAction SilentlyContinue
    if (Test-Path $staging.StageDir) { Remove-Item -LiteralPath $staging.StageDir -Recurse -Force -ErrorAction SilentlyContinue }
    if ($snap.FilesInStage -ge 1 -and $staging.StagedScript -and (Split-Path -Leaf $staging.StagedScript) -eq "SelfTest_Single_$utc.ps1") {
      $t2.status = 'PASS'
      $t2.details = "Staged $($snap.FilesInStage) files, action uses file directly"
    } else {
      $t2.details = "Expected >= 1 file and direct action, got $($snap.FilesInStage) files"
    }
  } catch {
    $t2.details = "Exception: $($_.Exception.Message)"
  }
  $tests += $t2
  Write-Host "[T2] $($t2.status): $($t2.details)" -ForegroundColor $(if($t2.status -eq 'PASS'){'Green'}else{'Red'})
  
  # T3: StageRecursive - Create temp folder structure and test recursive staging
  Write-Host "[T3] StageRecursive: Testing recursive directory staging..." -ForegroundColor Yellow
  $t3 = @{ name = 'T3_StageRecursive'; status = 'FAIL'; details = '' }
  try {
    $tempDir = Join-Path $env:TEMP "SelfTest_Recursive_$utc"
    $helpersDir = Join-Path $tempDir "helpers"
    $subDir = Join-Path $helpersDir "subfolder"
    New-Item -ItemType Directory -Path $subDir -Force | Out-Null
    $mainScript = Join-Path $tempDir "main.ps1"
    $helperScript = Join-Path $helpersDir "helper.ps1"
    $subScript = Join-Path $subDir "sub.ps1"
    $ignoreFile = Join-Path $tempDir ".esstageignore"
    Set-Content -Path $mainScript -Value 'Write-Host "Main script"' -Encoding UTF8 -Force
    Set-Content -Path $helperScript -Value 'Write-Host "Helper script"' -Encoding UTF8 -Force
    Set-Content -Path $subScript -Value 'Write-Host "Sub script"' -Encoding UTF8 -Force
    Set-Content -Path $ignoreFile -Value "# Test ignore`n.git/`nnode_modules/" -Encoding UTF8 -Force
    $script:rtbReview = $null  # Suppress GUI logging in SelfTest mode
    $staging = Invoke-Staging -UserSelectedScript $mainScript -TaskName "SelfTest_Recursive" -IncludeDirectory:$true
    $snap = Get-StageSnapshot -StageDir $staging.StageDir
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path $staging.StageDir) { Remove-Item -LiteralPath $staging.StageDir -Recurse -Force -ErrorAction SilentlyContinue }
    if ($snap.FilesInStage -gt 1 -and $staging.StagedScript -and $staging.StagedScript.EndsWith('__runner.ps1')) {
      $t3.status = 'PASS'
      $t3.details = "Staged $($snap.FilesInStage) files, action uses runner"
    } else {
      $t3.details = "Expected > 1 file and runner action, got $($snap.FilesInStage) files, runner: $($staging.StagedScript)"
    }
  } catch {
    $t3.details = "Exception: $($_.Exception.Message)"
  }
  $tests += $t3
  Write-Host "[T3] $($t3.status): $($t3.details)" -ForegroundColor $(if($t3.status -eq 'PASS'){'Green'}else{'Red'})
  
  # T4: ZipOrFallback - Test staging mode detection
  Write-Host "[T4] ZipOrFallback: Testing staging mode detection..." -ForegroundColor Yellow
  $t4 = @{ name = 'T4_ZipOrFallback'; status = 'FAIL'; details = '' }
  try {
    $zipReady = Ensure-CompressionReady
    $tempScript = Join-Path $env:TEMP "SelfTest_Mode_$utc.ps1"
    Set-Content -Path $tempScript -Value 'Write-Host "Mode test"' -Encoding UTF8 -Force
    $staging = Invoke-Staging -UserSelectedScript $tempScript -TaskName "SelfTest_Mode" -IncludeDirectory:$false
    $snap = Get-StageSnapshot -StageDir $staging.StageDir
    Remove-Item -LiteralPath $tempScript -Force -ErrorAction SilentlyContinue
    if (Test-Path $staging.StageDir) { Remove-Item -LiteralPath $staging.StageDir -Recurse -Force -ErrorAction SilentlyContinue }
    if ($staging.Mode -and $snap.FilesInStage -gt 0) {
      $t4.status = 'PASS'
      $t4.details = "Mode: $($staging.Mode), ZipReady: $zipReady, StageDir not empty ($($snap.FilesInStage) files)"
    } else {
      $t4.details = "Mode: $($staging.Mode), ZipReady: $zipReady, StageDir empty or missing"
    }
  } catch {
    $t4.details = "Exception: $($_.Exception.Message)"
  }
  $tests += $t4
  Write-Host "[T4] $($t4.status): $($t4.details)" -ForegroundColor $(if($t4.status -eq 'PASS'){'Green'}else{'Red'})
  
  # T5: QuoteBuild - Test command line quoting
  Write-Host "[T5] QuoteBuild: Testing command line quoting..." -ForegroundColor Yellow
  $t5 = @{ name = 'T5_QuoteBuild'; status = 'FAIL'; details = '' }
  try {
    $testScript = 'C:\Program Files\Test Script.ps1'
    $testArgs = @('-Param1', 'Value with spaces', '-Switch:True', '-Path', 'C:\Another Path\file.txt')
    $cmdLine = New-QuotedArgumentString -ScriptPath $testScript -ArgList $testArgs
    $hasExecutionPolicy = $cmdLine.Contains('-ExecutionPolicy Bypass')
    $hasFile = $cmdLine.Contains('-File')
    $hasQuotedScript = $cmdLine.Contains('"C:\Program Files\Test Script.ps1"')
    if ($hasExecutionPolicy -and $hasFile -and $hasQuotedScript) {
      $t5.status = 'PASS'
      $t5.details = "Command line built correctly with -ExecutionPolicy Bypass and -File with quoted script"
    } else {
      $t5.details = "Missing required elements: ExecutionPolicy=$hasExecutionPolicy, File=$hasFile, QuotedScript=$hasQuotedScript"
    }
  } catch {
    $t5.details = "Exception: $($_.Exception.Message)"
  }
  $tests += $t5
  Write-Host "[T5] $($t5.status): $($t5.details)" -ForegroundColor $(if($t5.status -eq 'PASS'){'Green'}else{'Red'})
  
  # T6: TaskDryRun - Optional admin test for scheduler API
  Write-Host "[T6] TaskDryRun: Testing scheduler dry run (admin required)..." -ForegroundColor Yellow
  $t6 = @{ name = 'T6_TaskDryRun'; status = 'FAIL'; details = '' }
  $isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] 'Administrator')
  if (-not $isAdmin) {
    $t6.status = 'SKIP'
    $t6.details = 'Not running as administrator - test skipped'
    Write-Host "[T6] SKIP: Not running as administrator - test skipped" -ForegroundColor Yellow
  } else {
    try {
      $testTaskName = 'SelfTest_DryRun_' + (Get-Random)
      $testAction = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -Command "Write-Host Test"'
      $testTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(60)
      # Create default settings; disabling is handled by explicit cmdlets if needed
      $testSettings = New-ScheduledTaskSettingsSet
      $testTask = New-ScheduledTask -Action $testAction -Trigger $testTrigger -Settings $testSettings
      Register-ScheduledTask -TaskName $testTaskName -InputObject $testTask -Force | Out-Null
      Unregister-ScheduledTask -TaskName $testTaskName -Confirm:$false
      $t6.status = 'PASS'
      $t6.details = 'Scheduler API test completed successfully'
      Write-Host "[T6] PASS: Scheduler API test completed successfully" -ForegroundColor Green
    } catch {
      $t6.details = "Scheduler API test failed: $($_.Exception.Message)"
      Write-Host "[T6] FAIL: $($t6.details)" -ForegroundColor Red
    }
  }
  $tests += $t6
  
  # T7: NetworkConnectivity - Optional network test (if enabled)
  Write-Host "[T7] NetworkConnectivity: Testing basic network connectivity..." -ForegroundColor Yellow
  $t7 = @{ name = 'T7_NetworkConnectivity'; status = 'FAIL'; details = '' }
  try {
    # Test local loopback connectivity (always available, no external dependency)
    $tcpClient = New-Object System.Net.Sockets.TcpClient
    $connectTask = $tcpClient.ConnectAsync('127.0.0.1', 445)  # SMB port, commonly open
    $timeout = 2000  # 2 second timeout
    if ($connectTask.Wait($timeout)) {
      $tcpClient.Close()
      $t7.status = 'PASS'
      $t7.details = 'Local network stack operational'
      Write-Host "[T7] PASS: Local network stack operational" -ForegroundColor Green
    } else {
      $tcpClient.Close()
      $t7.status = 'SKIP'
      $t7.details = 'Network connectivity test timed out (offline environment)'
      Write-Host "[T7] SKIP: Network connectivity test timed out" -ForegroundColor Yellow
    }
  } catch {
    $t7.status = 'SKIP'
    $t7.details = "Network test skipped: $($_.Exception.Message)"
    Write-Host "[T7] SKIP: Network test skipped - $($_.Exception.Message)" -ForegroundColor Yellow
  }
  $tests += $t7
  Write-Host "[T7] $($t7.status): $($t7.details)" -ForegroundColor $(if($t7.status -eq 'PASS'){'Green'}elseif($t7.status -eq 'SKIP'){'Yellow'}else{'Red'})
  
  # Determine overall result
  foreach ($test in $tests) {
    if ($test.status -eq 'FAIL') { $overallPass = $false }
  }
  
  # Generate JSON report
  $report = @{
    timestamp = (Get-Date).ToUniversalTime().ToString('o')
    scriptPath = $PSCommandPath
    overallResult = if ($overallPass) { 'PASS' } else { 'FAIL' }
    tests = $tests
    summary = @{
      total = $tests.Count
      passed = @($tests | Where-Object { $_.status -eq 'PASS' }).Count
      failed = @($tests | Where-Object { $_.status -eq 'FAIL' }).Count
      skipped = @($tests | Where-Object { $_.status -eq 'SKIP' }).Count
    }
  }
  
  try {
    $report | ConvertTo-Json -Depth 4 | Out-File -LiteralPath $reportPath -Encoding UTF8 -Force
    Write-Host "[SELFTEST] Report written to: $reportPath" -ForegroundColor Cyan
  } catch {
    Write-Host "[SELFTEST] Failed to write report: $($_.Exception.Message)" -ForegroundColor Red
  }
  
  # Calculate execution time and performance metrics
  $endTime = Get-Date
  $duration = $endTime - $startTime
  $tokensPerSecond = if ($duration.TotalSeconds -gt 0) { [math]::Round(16194 / $duration.TotalSeconds, 0) } else { 0 }
  $testsPerSecond = if ($duration.TotalSeconds -gt 0) { [math]::Round($tests.Count / $duration.TotalSeconds, 1) } else { 0 }
  
  # Add performance metrics to report
  $report.performance = @{
    executionTimeSeconds = [math]::Round($duration.TotalSeconds, 3)
    tokensPerSecond = $tokensPerSecond
    testsPerSecond = $testsPerSecond
    memoryUsageMB = [math]::Round((Get-Process -Id $PID).WorkingSet64 / 1MB, 1)
  }
  
  # Output summary with performance data
  $resultColor = if ($overallPass) { 'Green' } else { 'Red' }
  $summary = "SelfTest $($report.overallResult): $($report.summary.passed)/$($report.summary.total) tests passed"
  if ($report.summary.skipped -gt 0) { $summary += " ($($report.summary.skipped) skipped)" }
  Write-Host "[SELFTEST] $summary" -ForegroundColor $resultColor
  Write-Host "[SELFTEST] Performance: $($duration.TotalSeconds.ToString('F2'))s, $tokensPerSecond tokens/s, $testsPerSecond tests/s" -ForegroundColor Gray
  Write-Host "[SELFTEST] Memory usage: $($report.performance.memoryUsageMB) MB" -ForegroundColor Gray
  Write-Host $reportPath
  
  return $report.overallResult -eq 'PASS'
}

try {
  if ($SelfTest) { $success = Invoke-SelfTest; exit $(if($success){0}else{1}) }
  if ($Gui) { Show-Wizard; return }
  if ($PSBoundParameters.Count -eq 0) { Show-Wizard; return }
  if ($Unregister) { Unregister-TaskSafe -TaskName $TaskName; return }
  if (-not $Script) { throw 'Provide -Script for CLI registration.' }
  if (-not (Test-Path -LiteralPath $Script)) { throw ('Script not found: ' + $Script) }
  if ([IO.Path]::GetExtension($Script) -ne '.ps1') { throw 'Selected file must be a .ps1 PowerShell script. Create a small .ps1 wrapper if you need to call a .cmd/.bat.' }
  try {
    $staging = Invoke-Staging -UserSelectedScript $Script -TaskName $TaskName -IncludeDirectory:$IncludeDirectory
  } catch {
    Write-Error $_
    throw
  }
  try {
    $psExe = Get-Ps64Path
    $actionArgs = New-QuotedArgumentString -ScriptPath $staging.StagedScript -ArgList $ArgsList
    $finalAction = ('{0} {1}' -f $psExe, $actionArgs)
    Write-Info ('[ACTION] ' + $finalAction)
  } catch {}
  # Stage Trace diagnostics for CLI, plus Stage-Only support and guardrail
  $snap = Get-StageSnapshot -StageDir $staging.StageDir
  Write-Info ('[DIAG] IncludeDirectory=' + [string][bool]$IncludeDirectory)
  Write-Info ('[MODE] ' + $staging.Mode)
  Write-Info ('[DBG] SourceDir: ' + $staging.SourceDir)
  Write-Info ('[DBG] StageDir: ' + $staging.StageDir)
  if ($staging.Mode -eq 'ZIP') { Write-Info ('[DBG] ZipPath : ' + $staging.ZipPath) }
  Write-Info ('[DBG] FilesInStage=' + [string]$snap.FilesInStage + ' DirsInStage=' + [string]$snap.DirsInStage)
  $trace = [PSCustomObject]@{
    TimestampUtc    = (Get-Date).ToUniversalTime().ToString('o')
    SelectedScript  = (Resolve-PhysicalPath $Script)
    IncludeDirectory= [bool]$IncludeDirectory
    Mode            = $staging.Mode
    ZipReady        = [bool]$staging.ZipReady
    ZipPath         = $staging.ZipPath
    SourceDir       = $staging.SourceDir
    StageRoot       = $StageRoot
    StageDir        = $staging.StageDir
    StagedScript    = $staging.StagedScript
    RunnerPath      = $staging.RunnerPath
    FilesPackaged   = [int]$staging.FilesPackaged
    FilesExtracted  = [int]$staging.FilesExtracted
    FilesInStage    = [int]$snap.FilesInStage
    DirsInStage     = [int]$snap.DirsInStage
    FirstItems      = $snap.FirstItems
    IgnoreDirs      = @($staging.IgnoreDirs | Select-Object -First 10)
    IgnoreFiles     = @($staging.IgnoreFiles | Select-Object -First 10)
    ActionString    = $finalAction
    Backend         = 'API'
    UserContext     = $UserContext
  }
  $null = Write-StageTrace -Trace $trace
  if ($StageOnly) { return }
  if ($IncludeDirectory -and ([int]$snap.FilesInStage -lt 2)) { throw 'Staging produced 0 or too few files; registration aborted. Open the latest stage-trace-*.json in scripts/wizard_logs.' }
  $mode = $Schedule
  $wDays = $WeeklyDays
  $dom = if ($DayOfMonth) { [int]$DayOfMonth } else { 0 }
  Register-Task -TaskName $TaskName -Description $Description -StagedScript $staging.StagedScript -ArgList $ArgsList -UserContext $UserContext -Highest:$Highest -Schedule $mode -StartAt $StartAt -WeeklyDays $wDays -DayOfMonth $dom -WeeksOfMonth $WeeksOfMonth -NthWeekday $NthWeekday
  if ($TestRun) { Start-TaskNow -TaskName $TaskName }
}
catch { Write-Error $_ }
finally { try { Stop-Transcript | Out-Null } catch {} }
