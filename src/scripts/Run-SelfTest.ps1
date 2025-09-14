#requires -Version 5.1
<#
.SYNOPSIS
Simple test runner for EvaluateStigScheduler SelfTest harness

.DESCRIPTION
Automation-friendly wrapper for running SelfTest validation.
Returns proper exit codes for CI/CD integration.

.PARAMETER ScriptPath
Path to the EvaluateStigScheduler script to test. Defaults to dev script.

.PARAMETER Quiet
Suppress console output except for final result.

.PARAMETER AdminRequired
Fail if not running as administrator (for T6 TaskDryRun test).

.EXAMPLE
.\Run-SelfTest.ps1
Runs SelfTest on the dev script with full output.

.EXAMPLE
.\Run-SelfTest.ps1 -Quiet
Runs SelfTest with minimal output for CI.

.EXAMPLE
.\Run-SelfTest.ps1 -AdminRequired
Requires admin privileges and fails T6 test if not elevated.
#>

[CmdletBinding()]
param(
    [string]$ScriptPath,
    [switch]$Quiet,
    [switch]$AdminRequired
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    # Set default script path if not provided
    if (-not $ScriptPath) {
        $ScriptPath = Join-Path (Split-Path -Parent $PSCommandPath) '..\EvaluateStigScheduler_dev.ps1'
    }
    
    # Validate script exists
    if (-not (Test-Path -LiteralPath $ScriptPath)) {
        throw "Script not found: $ScriptPath"
    }

    # Check admin requirement
    if ($AdminRequired) {
        $isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        if (-not $isAdmin) {
            throw "AdminRequired specified but not running as administrator"
        }
    }

    if (-not $Quiet) {
        Write-Host "Running SelfTest on: $ScriptPath" -ForegroundColor Cyan
    }

    # Execute SelfTest
    $result = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ScriptPath -SelfTest
    $exitCode = $LASTEXITCODE

    if (-not $Quiet) {
        Write-Host "SelfTest completed with exit code: $exitCode" -ForegroundColor $(if($exitCode -eq 0){'Green'}else{'Red'})
    }

    # Parse result for summary
    if ($result -and $result.Count -gt 0) {
        $summaryLine = $result | Where-Object { $_ -match 'SelfTest (PASS|FAIL):' } | Select-Object -Last 1
        $reportLine = $result | Where-Object { $_ -match 'TestReport-.*\.json$' } | Select-Object -Last 1
        
        if ($summaryLine) {
            Write-Host $summaryLine -ForegroundColor $(if($exitCode -eq 0){'Green'}else{'Red'})
        }
        if ($reportLine -and -not $Quiet) {
            Write-Host "Report: $reportLine" -ForegroundColor Gray
        }
    }

    exit $exitCode

} catch {
    Write-Error "Test runner failed: $($_.Exception.Message)"
    exit 1
}
