#requires -Version 5.1
<#
.SYNOPSIS
SelfTest report viewer utility

.DESCRIPTION
Displays SelfTest JSON reports in a user-friendly format.
Can show the latest report or a specific report file.

.PARAMETER ReportPath
Path to specific JSON report file. If not provided, shows the latest report.

.PARAMETER ShowDetails
Include detailed test information in the output.

.PARAMETER Raw
Display raw JSON content instead of formatted output.

.EXAMPLE
.\View-TestReport.ps1
Shows the latest SelfTest report in formatted view.

.EXAMPLE
.\View-TestReport.ps1 -ShowDetails
Shows the latest report with detailed test information.

.EXAMPLE
.\View-TestReport.ps1 -ReportPath "TestReport-20250912_050324.json" -Raw
Shows specific report in raw JSON format.
#>

[CmdletBinding()]
param(
    [string]$ReportPath,
    [switch]$ShowDetails,
    [switch]$Raw
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $PSCommandPath
$LogDir = Join-Path $ScriptDir 'wizard_logs'

try {
    # Find report file
    if ($ReportPath) {
        if (-not (Test-Path $ReportPath)) {
            $fullPath = Join-Path $LogDir $ReportPath
            if (-not (Test-Path $fullPath)) {
                throw "Report file not found: $ReportPath"
            }
            $ReportPath = $fullPath
        }
    } else {
        # Find latest report
        $reports = Get-ChildItem -Path $LogDir -Filter "TestReport-*.json" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending
        if (-not $reports) {
            throw "No SelfTest reports found in $LogDir"
        }
        $ReportPath = $reports[0].FullName
        Write-Host "Using latest report: $(Split-Path -Leaf $ReportPath)" -ForegroundColor Gray
    }

    # Load and parse report
    $content = Get-Content -Path $ReportPath -Raw -Encoding UTF8
    $report = $content | ConvertFrom-Json

    if ($Raw) {
        Write-Output $content
        return
    }

    # Display formatted report
    Write-Host ""
    Write-Host "=== SelfTest Report ===" -ForegroundColor Cyan
    Write-Host "File: $(Split-Path -Leaf $ReportPath)" -ForegroundColor Gray
    Write-Host "Generated: $($report.timestamp)" -ForegroundColor Gray
    Write-Host "Script: $($report.scriptPath)" -ForegroundColor Gray
    Write-Host ""

    # Summary
    $resultColor = if ($report.overallResult -eq 'PASS') { 'Green' } else { 'Red' }
    Write-Host "Overall Result: $($report.overallResult)" -ForegroundColor $resultColor
    Write-Host "Tests Passed: $($report.summary.passed)/$($report.summary.total)" -ForegroundColor Green
    if ($report.summary.failed -gt 0) {
        Write-Host "Tests Failed: $($report.summary.failed)" -ForegroundColor Red
    }
    if ($report.summary.skipped -gt 0) {
        Write-Host "Tests Skipped: $($report.summary.skipped)" -ForegroundColor Yellow
    }
    Write-Host ""

    # Test results
    Write-Host "=== Test Results ===" -ForegroundColor Cyan
    foreach ($test in $report.tests) {
        $statusColor = switch ($test.status) {
            'PASS' { 'Green' }
            'FAIL' { 'Red' }
            'SKIP' { 'Yellow' }
            default { 'White' }
        }
        
        $statusIcon = switch ($test.status) {
            'PASS' { '✅' }
            'FAIL' { '❌' }
            'SKIP' { '⏭️' }
            default { '❓' }
        }

        Write-Host "$statusIcon $($test.name): $($test.status)" -ForegroundColor $statusColor
        
        if ($ShowDetails -and $test.details) {
            Write-Host "   Details: $($test.details)" -ForegroundColor Gray
        }
    }

    Write-Host ""

} catch {
    Write-Host "Error viewing report: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
