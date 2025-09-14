#requires -Version 5.1
<#
Dummy-Evaluate.ps1

Purpose:
- Sample script to exercise the Scheduler Wizard without Evaluate-STIG.
- Accepts CLI arguments (e.g., -OutputPath) and writes a host info text file.

Usage examples:
  powershell -NoProfile -ExecutionPolicy Bypass -File .\Dummy-Evaluate.ps1
  powershell -NoProfile -ExecutionPolicy Bypass -File .\Dummy-Evaluate.ps1 -OutputPath "C:\Users\Public\Documents"

Outputs:
- <OutputPath>\HostInfo_<COMPUTERNAME>_<yyyyMMdd_HHmmss>.txt

Functions included:
- Get-HostInfo
- Get-LastLoggedOnUser
#>

[CmdletBinding()]
param(
  [Parameter(Mandatory=$false)]
  [string]$OutputPath = 'C:\Users\Public\Documents',

  [Parameter(Mandatory=$false)]
  [string]$FileNamePrefix = 'HostInfo'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-LastLoggedOnUser {
  try {
    $regPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\LogonUI'
    $v1 = (Get-ItemProperty -Path $regPath -Name 'LastLoggedOnUser' -ErrorAction SilentlyContinue).LastLoggedOnUser
    $v2 = (Get-ItemProperty -Path $regPath -Name 'LastLoggedOnSAMUser' -ErrorAction SilentlyContinue).LastLoggedOnSAMUser
    if ($v1) { return [string]$v1 }
    if ($v2) { return [string]$v2 }
  } catch {}
  return ''
}

function Get-HostInfo {
  $info = [ordered]@{}
  $info.Hostname = $env:COMPUTERNAME

  # Try to get a primary IPv4 address (non-loopback, up)
  try {
    $ip = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
      Where-Object { $_.IPAddress -ne '127.0.0.1' -and $_.ValidLifetime -ne ([TimeSpan]::Zero) -and $_.PrefixOrigin -ne 'WellKnown' } |
      Sort-Object -Property SkipAsSource, AddressState |
      Select-Object -ExpandProperty IPAddress -First 1
    if (-not $ip) {
      $ip = (Test-Connection -ComputerName $env:COMPUTERNAME -Count 1 -ErrorAction SilentlyContinue).IPv4Address.IPAddressToString
    }
    $info.IPv4 = [string]$ip
  } catch {
    $info.IPv4 = ''
  }

  # Serial number (fallbacks)
  try {
    $sn = (Get-CimInstance -ClassName Win32_BIOS -ErrorAction Stop).SerialNumber
    if (-not $sn) { $sn = (Get-CimInstance -ClassName Win32_ComputerSystemProduct -ErrorAction Stop).IdentifyingNumber }
    $info.SerialNumber = [string]$sn
  } catch { $info.SerialNumber = '' }

  # Last logged-on user
  $info.LastLoggedOnUser = Get-LastLoggedOnUser

  return [pscustomobject]$info
}

# Ensure output path exists
if (-not (Test-Path -LiteralPath $OutputPath)) {
  New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
}

$hi = Get-HostInfo
$ts = Get-Date -Format 'yyyyMMdd_HHmmss'
$outFile = Join-Path -Path $OutputPath -ChildPath ("{0}_{1}_{2}.txt" -f $FileNamePrefix, $hi.Hostname, $ts)

# Compose content
$content = @()
$content += "Hostname:        {0}" -f $hi.Hostname
$content += "IPv4 Address:    {0}" -f ($hi.IPv4   | ForEach-Object { if ($_){$_} else {'<none>'} })
$content += "Serial Number:   {0}" -f ($hi.SerialNumber | ForEach-Object { if ($_){$_} else {'<none>'} })
$content += "Last Logged User:{0}" -f ($hi.LastLoggedOnUser | ForEach-Object { if ($_){' ' + $_} else {' <unknown>'} })

# Write file
$content | Out-File -FilePath $outFile -Encoding UTF8 -Force

Write-Host "Saved: $outFile" -ForegroundColor Green
