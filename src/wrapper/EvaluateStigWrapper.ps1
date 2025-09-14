#requires -Version 5.1
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$ScriptPath,
  [string]$OutputFolder,
  [ValidateSet('Latest','KeepN','Unlimited')][string]$RetentionMode = 'Unlimited',
  [ValidateRange(1, 1000)][int]$RetentionN = 4,
  [string]$MonitorFolder,
  [ValidateSet('NewestByVersion','NewestByDate')][string]$Rule = 'NewestByDate',
  [string]$LogDir = 'C:\\ProgramData\\STIG\\logs',
  [ValidateRange(1,100)][int]$MaxLogFiles = 7,
  [ValidateRange(1,1024)][int]$MaxLogSizeMB = 2
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Import-PSLogsLocal {
  $psLogs = Join-Path $PSScriptRoot '..\\scripts\\PSLogs.ps1'
  if (-not (Test-Path -LiteralPath $psLogs)) { throw 'PSLogs.ps1 not found near wrapper.' }
  . $psLogs
}

function Read-WrapperConfig {
  $cfgPath = Join-Path $PSScriptRoot 'wrapper.config.json'
  if (Test-Path -LiteralPath $cfgPath) {
    try { return Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json -ErrorAction Stop } catch { return $null }
  }
  return $null
}

function Select-CandidateByDate([string]$Folder){
  $files = @(Get-ChildItem -LiteralPath $Folder -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)
  if ($files.Count -gt 0) { return $files[0].FullName } else { return $null }
}
function Parse-VersionFromName([string]$name){
  # Extract something like 1.2.3 from the filename
  $m = [regex]::Match($name, '(\d+)(?:\.(\d+))?(?:\.(\d+))?')
  if ($m.Success){ return [Version]('{0}.{1}.{2}' -f ($m.Groups[1].Value), ($m.Groups[2].Value -as [int] | ForEach-Object { if($_){$_} else {0}}), ($m.Groups[3].Value -as [int] | ForEach-Object { if($_){$_} else {0}})) }
  return $null
}
function Select-CandidateByVersion([string]$Folder){
  $best = $null; $bestVer = [Version]'0.0.0.0'
  foreach($f in (Get-ChildItem -LiteralPath $Folder -File -ErrorAction SilentlyContinue)){
    $v = Parse-VersionFromName $f.Name
    if ($v -and $v -gt $bestVer) { $bestVer = $v; $best = $f.FullName }
  }
  return $best
}

function Is-SystemSafePath([string]$Path){
  try {
    $full = [IO.Path]::GetFullPath($Path)
    $pgm = [IO.Path]::GetFullPath((Join-Path $env:ProgramData '.'))
    return $full.StartsWith($pgm, [System.StringComparison]::OrdinalIgnoreCase)
  } catch { return $false }
}

function Invoke-Retention {
  [CmdletBinding()] param(
    [Parameter(Mandatory)][string]$Folder,
    [ValidateSet('Latest','KeepN','Unlimited')][string]$Mode,
    [int]$Keep = 4
  )
  $kept = 0; $deleted = 0
  if (-not (Test-Path -LiteralPath $Folder)) { return @{ kept=$kept; deleted=$deleted } }
  if (-not (Is-SystemSafePath $Folder)) { return @{ kept=$kept; deleted=$deleted } }
  $items = @(Get-ChildItem -LiteralPath $Folder -Filter '*.ckl' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)
  if ($Mode -eq 'Unlimited') { return @{ kept=$items.Count; deleted=0 } }
  $protect = {
    param([IO.FileInfo]$fi)
    $n = $fi.Name
    if ($n -match '^(?i:latest[\._\-\s])') { return $true }
    if ($n -match '^(?i:index)') { return $true }
    return $false
  }
  $i = 0
  foreach($f in $items){
    if (& $protect $f) { $kept++; continue }
    $i++
    $limit = if ($Mode -eq 'Latest') { 1 } else { [Math]::Max(1, $Keep) }
    if ($i -le $limit) { $kept++ } else { try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; $deleted++ } catch { } }
  }
  return @{ kept=$kept; deleted=$deleted }
}

function Build-ProcessSpec([string]$Target, [string[]]$InnerArgs){
  # If target is a .ps1, invoke via powershell.exe; else invoke directly
  $ext = [IO.Path]::GetExtension($Target)
  if ([string]::Equals($ext, '.ps1', [System.StringComparison]::OrdinalIgnoreCase)){
    $ps = (Get-Command powershell.exe).Source
    $argLine = @('-NoProfile','-ExecutionPolicy','Bypass','-File', '"' + ($Target -replace '"','\"') + '"')
    if ($InnerArgs) { $argLine += ($InnerArgs | ForEach-Object { if($_ -match '\s|"'){ '"' + ($_ -replace '"','\"') + '"' } else { $_ } }) }
    return @{ FilePath=$ps; Args=$argLine }
  } else {
    $argLine = @()
    if ($InnerArgs) { $argLine += ($InnerArgs | ForEach-Object { if($_ -match '\s|"'){ '"' + ($_ -replace '"','\"') + '"' } else { $_ } }) }
    return @{ FilePath=$Target; Args=$argLine }
  }
}

try {
  Import-PSLogsLocal
  # Config precedence: explicit params -> config file -> defaults
  $cfg = Read-WrapperConfig
  if ($cfg) {
    if ($cfg.LogDir)        { $LogDir = [string]$cfg.LogDir }
    if ($cfg.MaxLogFiles)   { $MaxLogFiles = [int]$cfg.MaxLogFiles }
    if ($cfg.MaxLogSizeMB)  { $MaxLogSizeMB = [int]$cfg.MaxLogSizeMB }
    if ($cfg.OutputFolder)  { $OutputFolder = [string]$cfg.OutputFolder }
    if ($cfg.RetentionMode) { $RetentionMode = [string]$cfg.RetentionMode }
    if ($cfg.RetentionN)    { $RetentionN = [int]$cfg.RetentionN }
    if ($cfg.MonitorFolder) { $MonitorFolder = [string]$cfg.MonitorFolder }
    if ($cfg.Rule)          { $Rule = [string]$cfg.Rule }
  }
  Initialize-PSLogs -LogDirectory $LogDir -BaseName 'run' -MaxFiles $MaxLogFiles -MaxSizeMB $MaxLogSizeMB | Out-Null
  Write-PSLog -Level Info -Message 'Wrapper start' -Data @{ scriptPath = $ScriptPath; outputFolder = $OutputFolder; retentionMode = $RetentionMode; retentionN = $RetentionN; monitorFolder = $MonitorFolder; rule = $Rule }

  $innerArgs = @()
  if ($args -and $args.Count -gt 0) { $innerArgs = @($args) }

  $selected = $null
  if ($MonitorFolder -and (Test-Path -LiteralPath $MonitorFolder)){
    $selected = if ($Rule -eq 'NewestByVersion') { Select-CandidateByVersion $MonitorFolder } else { Select-CandidateByDate $MonitorFolder }
    if ($selected) {
      $pointer = Join-Path $MonitorFolder 'Evaluate-STIG-current.txt'
      try {
        $tmp = $pointer + '.tmp'
        Set-Content -LiteralPath $tmp -Value $selected -Encoding UTF8 -Force
        Move-Item -LiteralPath $tmp -Destination $pointer -Force
      } catch {}
    }
  }

  $target = if ($selected) { $selected } else { $ScriptPath }
  $spec = Build-ProcessSpec -Target $target -InnerArgs $innerArgs
  Write-PSLog -Level Info -Message 'Invoking target' -Data @{ file = $spec.FilePath; args = ($spec.Args -join ' ') }

  $stdOut = Join-Path $env:TEMP ('es_out_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.log')
  $stdErr = Join-Path $env:TEMP ('es_err_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.log')
  $p = Start-Process -FilePath $spec.FilePath -ArgumentList $spec.Args -NoNewWindow -Wait -PassThru -RedirectStandardOutput $stdOut -RedirectStandardError $stdErr
  $code = if ($p) { [int]$p.ExitCode } else { $LASTEXITCODE }
  $elapsed = $null
  try { $elapsed = ($p.ExitTime - $p.StartTime).TotalSeconds } catch {}

  # Retention
  $ret = $null
  if ($OutputFolder) {
    $ret = Invoke-Retention -Folder $OutputFolder -Mode $RetentionMode -Keep $RetentionN
    Write-PSLog -Level Info -Message 'Retention applied' -Data @{ folder=$OutputFolder; mode=$RetentionMode; keep=$RetentionN; kept=$ret.kept; deleted=$ret.deleted }
  }

  # Compose summary
  $selDisp = if ($selected) { $selected } else { $ScriptPath }
  $summary = 'target="{0}" code={1} elapsed_s={2} kept={3} deleted={4}' -f $selDisp, $code, ([int]($elapsed | ForEach-Object { if($_){$_} else {0} })), ($ret.kept | ForEach-Object { if($_){$_} else {0} }), ($ret.deleted | ForEach-Object { if($_){$_} else {0} })
  Write-RunSummary -Summary $summary
  if ($code -ne 0) {
    $errTail = ''
    try { $errTail = (Get-Content -LiteralPath $stdErr -Tail 10 -ErrorAction SilentlyContinue) -join ' ' } catch {}
    Write-PSLog -Level Error -Message 'Target exited with non-zero code' -Data @{ code=$code; errTail=$errTail }
  } else {
    Write-PSLog -Level Info -Message 'Target completed successfully' -Data @{ code=$code }
  }
  exit $code
}
catch {
  try { Write-PSLog -Level Error -Message 'Wrapper failed' -Data @{ error = $_.ToString() } } catch {}
  exit 1
}

