#requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Info([string]$msg){ Write-Host $msg -ForegroundColor Cyan }
function Write-Ok([string]$msg){ Write-Host $msg -ForegroundColor Green }
function Write-Warn([string]$msg){ Write-Warning $msg }

# Safe, reusable path-separator chars
$Script:PathSepChars = @([char]0x5C, [char]0x2F)
function Trim-PathStart([string]$s){ if ($null -eq $s) { return $null } return $s.TrimStart($Script:PathSepChars) }
function Trim-PathEnd([string]$s){ if ($null -eq $s) { return $null } return $s.TrimEnd($Script:PathSepChars) }

function Resolve-PhysicalPath([string]$path){ try { (Resolve-Path -LiteralPath $path -ErrorAction Stop).ProviderPath } catch { $path } }

# Compression readiness
$Script:ZipReady = $false
function Ensure-CompressionReady {
  if ($Script:ZipReady -is [bool] -and $Script:ZipReady) { return $true }
  $ok = $false
  try {
    try { Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop } catch {}
    try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop } catch {}
    $t1=$null;$t2=$null;$t3=$null
    try { $t1=[System.IO.Compression.ZipFile] } catch {}
    try { $t2=[System.IO.Compression.ZipArchive] } catch {}
    try { $t3=[System.IO.Compression.ZipArchiveMode] } catch {}
    if ($t1 -and $t2 -and $t3) { $ok=$true }
  } catch {}
  $Script:ZipReady = [bool]$ok
  return $Script:ZipReady
}

function New-ZipFromDirectory {
  param(
    [Parameter(Mandatory)][string]$SourceDir,
    [Parameter(Mandatory)][string]$ZipPath,
    [string[]]$ExcludeDirs,
    [string[]]$ExcludeFiles
  )
  if (-not (Ensure-CompressionReady)) { throw 'Compression not available' }
  $src = Resolve-PhysicalPath $SourceDir
  if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force }
  $total = 0
  $files = @(Get-ChildItem -LiteralPath $src -Recurse -File -Force)
  $fs = [System.IO.File]::Open($ZipPath, [System.IO.FileMode]::Create)
  try {
    $zip = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create, $false)
    try {
      foreach ($f in $files) {
        $rel = Trim-PathStart($f.FullName.Substring($src.Length))
        $segs = $rel -split '[\\/]'
        $leaf = [IO.Path]::GetFileName($f.FullName)
        $skip = $false
        foreach ($d in @($ExcludeDirs)) { if ($segs -contains $d) { $skip = $true; break } }
        if (-not $skip) { foreach ($g in @($ExcludeFiles)) { if ($leaf -like $g) { $skip = $true; break } } }
        if ($skip) { continue }
        $entryName = ($rel -replace '\\','/')
        [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $f.FullName, $entryName, [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null
        $total++
      }
    } finally { if ($zip) { $zip.Dispose() } }
  } finally { if ($fs) { $fs.Dispose() } }
  return $total
}

function Expand-ZipToDirectory {
  param(
    [Parameter(Mandatory)][string]$ZipPath,
    [Parameter(Mandatory)][string]$Destination
  )
  if (-not (Ensure-CompressionReady)) { throw 'Compression not available' }
  if (-not (Test-Path -LiteralPath $Destination)) { New-Item -ItemType Directory -Path $Destination -Force | Out-Null }
  $count = 0
  $fs = [System.IO.File]::OpenRead($ZipPath)
  try {
    $zip = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Read, $false)
    try {
      foreach ($entry in $zip.Entries) {
        $target = Join-Path $Destination ($entry.FullName -replace '/', '\\')
        if ($entry.FullName.EndsWith('/')) { if (-not (Test-Path -LiteralPath $target)) { New-Item -ItemType Directory -Path $target -Force | Out-Null }; continue }
        $dir = Split-Path -Parent $target
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $entryStream = $entry.Open(); try { $out = [System.IO.File]::Open($target, [System.IO.FileMode]::Create); try { $entryStream.CopyTo($out) } finally { $out.Dispose() } } finally { $entryStream.Dispose() }
        $count++
      }
    } finally { if ($zip) { $zip.Dispose() } }
  } finally { if ($fs) { $fs.Dispose() } }
  return $count
}

function Get-EsStageIgnore($SourceDir){
  $ign = Join-Path $SourceDir '.esstageignore'
  $dirs=@(); $files=@()
  if (Test-Path $ign) {
    foreach($line in [System.IO.File]::ReadAllLines($ign)){
      $l=$line.Trim(); if(!$l -or $l.StartsWith('#')){ continue }
      if($l.EndsWith('\') -or $l -match '[/\\]$'){ $dirs += (Trim-PathEnd $l) }
      elseif($l.Contains('.') -and -not $l.EndsWith('*')){ $files += $l }
      else { $dirs += $l }
    }
  }
  $dirs += @('.git','node_modules','bin','obj','.vs','.idea','.venv','.vscode')
  return [PSCustomObject]@{ Dirs=$dirs; Files=$files }
}

function Get-StageSnapshot([Parameter(Mandatory)][string]$StageDir){
  $files=@(); $dirs=@(); $first5=@()
  try {
    if (Test-Path -LiteralPath $StageDir) {
      $files = @(Get-ChildItem -LiteralPath $StageDir -Recurse -File -Force -ErrorAction SilentlyContinue)
      $dirs  = @(Get-ChildItem -LiteralPath $StageDir -Recurse -Directory -Force -ErrorAction SilentlyContinue)
      $base = Resolve-PhysicalPath $StageDir
      $first5 = @($files | Select-Object -First 5 | ForEach-Object { Trim-PathStart($_.FullName.Substring($base.Length)) })
    }
  } catch {}
  return [PSCustomObject]@{ FilesInStage=[int](@($files).Count); DirsInStage=[int](@($dirs).Count); FirstItems=$first5 }
}

function Invoke-StagingPackage {
  param(
    [Parameter(Mandatory)][string]$SelectedScript,
    [Parameter(Mandatory)][string]$StageRoot,
    [Parameter(Mandatory)][string]$TaskName,
    [switch]$IncludeDirectory
  )
  if ([IO.Path]::GetExtension($SelectedScript) -ne '.ps1') { throw 'Selected script must be a .ps1 PowerShell file.' }
  if (-not (Test-Path -LiteralPath $SelectedScript)) { throw 'Script not found: ' + $SelectedScript }

  $StageRoot = Resolve-PhysicalPath $StageRoot
  if(-not (Test-Path $StageRoot)){ New-Item -ItemType Directory -Force -Path $StageRoot | Out-Null }
  $taskDirName = ($TaskName -replace '[^A-Za-z0-9._-]','_')
  $StageDir = Join-Path $StageRoot $taskDirName
  if(Test-Path $StageDir){ Remove-Item -Recurse -Force -LiteralPath $StageDir }
  New-Item -ItemType Directory -Force -Path $StageDir | Out-Null

  $srcScript = Resolve-PhysicalPath $SelectedScript
  $srcDir    = Resolve-PhysicalPath (Split-Path -Parent $srcScript)
  $stageDirPhys = Resolve-PhysicalPath $StageDir
  if($stageDirPhys.StartsWith($srcDir, [System.StringComparison]::OrdinalIgnoreCase)){
    throw "Invalid staging: StageDir '$stageDirPhys' is inside SourceDir '$srcDir'."
  }

  $Mode = 'SingleFile'; $ZipPath=$null; $FilesPackaged=0; $FilesExtracted=0; $Runner=$null; $ZipReady=$false
  if ($IncludeDirectory) {
    $ignore = Get-EsStageIgnore $srcDir
    $ZipReady = Ensure-CompressionReady
    if ($ZipReady) {
      $Mode = 'ZIP'
      $ZipPath = Join-Path $StageRoot ($taskDirName + '.zip')
      $FilesPackaged = New-ZipFromDirectory -SourceDir $srcDir -ZipPath $ZipPath -ExcludeDirs $ignore.Dirs -ExcludeFiles $ignore.Files
      $FilesExtracted = Expand-ZipToDirectory -ZipPath $ZipPath -Destination $StageDir
      $stagedScriptPhysical = Join-Path $StageDir (Split-Path -Leaf $srcScript)
      # Copy wrapper if available and create runner that prefers wrapper
      $Runner = Join-Path $StageDir '__runner.ps1'
      $wrapperSrc = Join-Path $PSScriptRoot '..\wrapper\EvaluateStigWrapper.ps1'
      $wrapperDst = Join-Path $StageDir 'EvaluateStigWrapper.ps1'
      $useWrapper = $false
      try { if (Test-Path -LiteralPath $wrapperSrc) { Copy-Item -LiteralPath $wrapperSrc -Destination $wrapperDst -Force; $useWrapper = $true } } catch {}
      $runnerContent = if ($useWrapper) {
@"
# auto-generated runner for $TaskName (wrapper)
Set-Location -LiteralPath `"$PSScriptRoot`"
`& `"$PSScriptRoot\EvaluateStigWrapper.ps1`" -ScriptPath `"$stagedScriptPhysical`" @args
"@
      } else {
@"
# auto-generated runner for $TaskName
Set-Location -LiteralPath `"$PSScriptRoot`"
`& `"$stagedScriptPhysical`" @args
"@
      }
      $runnerContent | Out-File -LiteralPath $Runner -Encoding UTF8 -Force
      $StagedScript = $Runner
    } else {
      $Mode = 'FallbackCopy'
      $robocopy = Join-Path $env:SystemRoot 'System32\robocopy.exe'
      if(-not (Test-Path $robocopy)){ throw 'robocopy.exe not found' }
      $rcArgs = @($srcDir, $stageDirPhys, '*', '/E', '/R:0', '/W:1', '/NFL', '/NDL', '/NP', '/XJ', '/MT:8')
      $dirList = @(); $fileList=@()
      if ($null -ne $ignore) {
        if ($ignore.PSObject.Properties.Match('Dirs')) { $dirList = @($ignore.Dirs | Where-Object { $_ }) }
        if ($ignore.PSObject.Properties.Match('Files')) { $fileList = @($ignore.Files | Where-Object { $_ }) }
      }
      if (@($dirList).Count -gt 0) { $rcArgs += @('/XD'); $rcArgs += $dirList | ForEach-Object { Join-Path $srcDir $_ } }
      if (@($fileList).Count -gt 0) { $rcArgs += @('/XF'); $rcArgs += $fileList | ForEach-Object { Join-Path $srcDir $_ } }
      $p = Start-Process -FilePath $robocopy -ArgumentList $rcArgs -NoNewWindow -PassThru -Wait
      if ($p.ExitCode -gt 7) { throw 'Robocopy failed with exit code ' + $p.ExitCode }
      $stagedScriptPhysical = Join-Path $stageDirPhys (Split-Path -Leaf $srcScript)
      # Copy wrapper if available and create runner that prefers wrapper
      $Runner = Join-Path $stageDirPhys '__runner.ps1'
      $wrapperSrc = Join-Path $PSScriptRoot '..\wrapper\EvaluateStigWrapper.ps1'
      $wrapperDst = Join-Path $stageDirPhys 'EvaluateStigWrapper.ps1'
      $useWrapper = $false
      try { if (Test-Path -LiteralPath $wrapperSrc) { Copy-Item -LiteralPath $wrapperSrc -Destination $wrapperDst -Force; $useWrapper = $true } } catch {}
      $runnerContent = if ($useWrapper) {
@"
# auto-generated runner for $TaskName (wrapper)
Set-Location -LiteralPath `"$PSScriptRoot`"
`& `"$PSScriptRoot\EvaluateStigWrapper.ps1`" -ScriptPath `"$stagedScriptPhysical`" @args
"@
      } else {
@"
# auto-generated runner for $TaskName
Set-Location -LiteralPath `"$PSScriptRoot`"
`& `"$stagedScriptPhysical`" @args
"@
      }
      $runnerContent | Out-File -LiteralPath $Runner -Encoding UTF8 -Force
      $StagedScript = $Runner
    }
  } else {
    # Single-file mode: copy script; include wrapper alongside for advanced features
    Copy-Item -LiteralPath $srcScript -Destination $StageDir -Force
    $StagedScript = Join-Path $StageDir (Split-Path -Leaf $srcScript)
    # Ship wrapper into stage so scheduled action can invoke it with -ScriptPath $StagedScript
    $Runner = $null
    try {
      $wrapperSrc = Join-Path $PSScriptRoot '..\wrapper\EvaluateStigWrapper.ps1'
      $wrapperDst = Join-Path $StageDir 'EvaluateStigWrapper.ps1'
      if (Test-Path -LiteralPath $wrapperSrc) { Copy-Item -LiteralPath $wrapperSrc -Destination $wrapperDst -Force }
    } catch {}
    $ignore = [PSCustomObject]@{ Dirs=@(); Files=@() }
  }

  $snap = Get-StageSnapshot -StageDir $StageDir
  return [PSCustomObject]@{
    Mode           = $Mode
    ZipReady       = [bool]$ZipReady
    ZipPath        = $ZipPath
    StageDir       = $StageDir
    StagedScript   = $StagedScript
    RunnerPath     = $Runner
    FilesPackaged  = [int]$FilesPackaged
    FilesExtracted = [int]$FilesExtracted
    FilesInStage   = [int]$snap.FilesInStage
    DirsInStage    = [int]$snap.DirsInStage
    FirstItems     = $snap.FirstItems
    SourceDir      = $srcDir
    IgnoreDirs     = @($ignore.Dirs | Select-Object -First 10)
    IgnoreFiles    = @($ignore.Files | Select-Object -First 10)
  }
}

function Test-StagePackage {
  [CmdletBinding()] param(
    [string]$Script,
    [switch]$IncludeDirectory,
    [string]$TaskName = 'StagePkg-Test',
    [string]$StageRoot = (Join-Path $env:ProgramData 'EvaluateStigScheduler')
  )
  if (-not $Script) {
    # Build a tiny test tree in temp
    $tmp = Join-Path $env:TEMP ('StagePkg_' + (Get-Date -Format 'yyyyMMdd_HHmmss'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $tmp 'data') -Force | Out-Null
    Set-Content -Path (Join-Path $tmp 'data\input.txt') -Value 'hello world' -Encoding UTF8
    $testPs1 = @"
param()
`$p = Join-Path `$PSScriptRoot 'data\input.txt'
if (Test-Path `$p) { Write-Output ('OK: ' + (Get-Content -LiteralPath `$p -Raw)) } else { Write-Output 'MISSING: data/input.txt' }
"@
    $Script = Join-Path $tmp 'test.ps1'
    $testPs1 | Out-File -LiteralPath $Script -Encoding UTF8 -Force
    Write-Info ('[TEST] Created sample at ' + $tmp)
  }
  $res = Invoke-StagingPackage -SelectedScript $Script -StageRoot $StageRoot -TaskName $TaskName -IncludeDirectory:$IncludeDirectory
  Write-Info ('Mode=' + $res.Mode + ' ZipReady=' + $res.ZipReady)
  Write-Info ('StageDir=' + $res.StageDir)
  Write-Info ('StagedScript=' + $res.StagedScript)
  Write-Info ('FilesInStage=' + $res.FilesInStage + ' DirsInStage=' + $res.DirsInStage)
  if ($res.FirstItems) { Write-Info ('FirstItems: ' + ($res.FirstItems -join ', ')) }
  return $res
}

<#
USAGE (from project root):
  # dot-source and run a quick test
  . .\src\scripts\StagePackage.ps1
  Test-StagePackage -IncludeDirectory
  Test-StagePackage -Script .\path\to\your.ps1 -IncludeDirectory

  # Integrate: call Invoke-StagingPackage from other scripts
#>
