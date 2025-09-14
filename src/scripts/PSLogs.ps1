#requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Simple, dependency-free structured logging with size-based rotation
# Usage:
#   Initialize-PSLogs -LogDirectory 'C:\ProgramData\STIG\logs' -BaseName 'run' -MaxFiles 7 -MaxSizeMB 2
#   Write-PSLog -Level Info -Message 'Starting'
#   Write-PSLog -Level Error -Message 'Failed' -Data @{ code = 1 }
#   Write-RunSummary -Summary "<one-line>"

if (-not (Get-Variable -Name PSLogState -Scope Script -ErrorAction SilentlyContinue)) {
  $script:PSLogState = [ordered]@{
    LogDirectory  = $null
    BaseName      = 'run'
    MaxFiles      = 7
    MaxSizeBytes  = 2MB
    CurrentPath   = $null
    SummaryPath   = $null
  }
}

function Initialize-PSLogs {
  [CmdletBinding()]
  param(
    [string]$LogDirectory = 'C:\ProgramData\STIG\logs',
    [string]$BaseName = 'run',
    [ValidateRange(1, 100)] [int]$MaxFiles = 7,
    [ValidateRange(1, 1024)] [int]$MaxSizeMB = 2
  )
  try {
    if (-not (Test-Path -LiteralPath $LogDirectory)) { New-Item -ItemType Directory -Path $LogDirectory -Force | Out-Null }
    $script:PSLogState.LogDirectory = $LogDirectory
    $script:PSLogState.BaseName = $BaseName
    $script:PSLogState.MaxFiles = [int]$MaxFiles
    $script:PSLogState.MaxSizeBytes = [long]$MaxSizeMB * 1MB
    $script:PSLogState.CurrentPath = Join-Path $LogDirectory ($BaseName + '.log')
    $script:PSLogState.SummaryPath = Join-Path $LogDirectory 'run-summaries.log'
    if (-not (Test-Path -LiteralPath $script:PSLogState.CurrentPath)) {
      '' | Out-File -LiteralPath $script:PSLogState.CurrentPath -Encoding UTF8 -Force
    }
    if (-not (Test-Path -LiteralPath $script:PSLogState.SummaryPath)) {
      '' | Out-File -LiteralPath $script:PSLogState.SummaryPath -Encoding UTF8 -Force
    }
    return $script:PSLogState.CurrentPath
  } catch {
    Write-Error -ErrorRecord $_
    throw
  }
}

function Get-PSLogPath { [CmdletBinding()] param() return $script:PSLogState.CurrentPath }

function Invoke-PSLogRotation {
  [CmdletBinding()] param()
  try {
    $path = $script:PSLogState.CurrentPath
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { return }
    $fi = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
    if (-not $fi) { return }
    if ([long]$fi.Length -lt [long]$script:PSLogState.MaxSizeBytes) { return }
    $max = [int]$script:PSLogState.MaxFiles
    if ($max -lt 1) { return }
    # Delete the oldest if exists
    $oldest = $path + '.' + ([string]($max - 1))
    if (Test-Path -LiteralPath $oldest) { Remove-Item -LiteralPath $oldest -Force -ErrorAction SilentlyContinue }
    # Shift N-2..0 -> N-1..1
    for ($i = $max - 2; $i -ge 0; $i--) {
      $src = if ($i -eq 0) { $path } else { $path + '.' + ([string]$i) }
      $dst = $path + '.' + ([string]($i + 1))
      if (Test-Path -LiteralPath $src) {
        try { Move-Item -LiteralPath $src -Destination $dst -Force -ErrorAction Stop } catch {}
      }
    }
    # Ensure new current exists
    '' | Out-File -LiteralPath $path -Encoding UTF8 -Force
  } catch { Write-Warning ('[PSLogs] rotation failed: ' + $_.Exception.Message) }
}

function Write-PSLog {
  [CmdletBinding()]
  param(
    [ValidateSet('Info','Warn','Error')][string]$Level = 'Info',
    [Parameter(Mandatory)][string]$Message,
    [hashtable]$Data
  )
  try {
    if (-not $script:PSLogState.CurrentPath) { Initialize-PSLogs | Out-Null }
    Invoke-PSLogRotation
    $entry = [ordered]@{
      time    = (Get-Date).ToString('s')
      level   = $Level
      message = $Message
    }
    if ($Data) { $entry.data = $Data }
    $json = ($entry | ConvertTo-Json -Compress)
    Add-Content -LiteralPath $script:PSLogState.CurrentPath -Value $json -Encoding UTF8
  } catch { Write-Warning ('[PSLogs] write failed: ' + $_.Exception.Message) }
}

function Write-RunSummary {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string]$Summary)
  try {
    if (-not $script:PSLogState.SummaryPath) { Initialize-PSLogs | Out-Null }
    $line = ('{0} {1}' -f (Get-Date).ToString('s'), $Summary)
    Add-Content -LiteralPath $script:PSLogState.SummaryPath -Value $line -Encoding UTF8
  } catch { Write-Warning ('[PSLogs] summary failed: ' + $_.Exception.Message) }
}

Export-ModuleMember -Function Initialize-PSLogs, Get-PSLogPath, Write-PSLog, Write-RunSummary

