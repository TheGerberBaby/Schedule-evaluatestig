#requires -Version 5.1
<#
.SYNOPSIS
Build validation pipeline for EvaluateStigScheduler

.DESCRIPTION
Validates the dev script before promotion to stable.
Integrates SelfTest harness with build process.

.PARAMETER FailOnSkipped
Fail the build if any tests are skipped (e.g., admin tests).

.PARAMETER Quiet
Suppress verbose output, show only results.

.EXAMPLE
.\validate.ps1
Runs full validation with standard output.

.EXAMPLE
.\validate.ps1 -FailOnSkipped -Quiet
Strict validation for CI/CD with minimal output.
#>

[CmdletBinding()]
param(
    [switch]$FailOnSkipped,
    [switch]$Quiet
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$BuildRoot = Split-Path -Parent $PSCommandPath
$ProjectRoot = Split-Path -Parent $BuildRoot
$DevScript = Join-Path $ProjectRoot 'src\EvaluateStigScheduler_dev.ps1'

try {
    if (-not $Quiet) {
        Write-Host "=== EvaluateStigScheduler Build Validation ===" -ForegroundColor Cyan
        Write-Host "Dev Script: $DevScript" -ForegroundColor Gray
    }

    # Step 1: Syntax validation via build.ps1
    if (-not $Quiet) { Write-Host "[STEP 1] Running syntax validation..." -ForegroundColor Yellow }
    $buildScript = Join-Path $BuildRoot 'build.ps1'
    if (Test-Path $buildScript) {
        try {
            $null = & $buildScript 2>&1
            if (-not $Quiet) { Write-Host "[STEP 1] ✅ Syntax validation passed" -ForegroundColor Green }
        } catch {
            throw "Build script failed: $($_.Exception.Message)"
        }
    } else {
        if (-not $Quiet) { Write-Host "[STEP 1] ⚠️ Build script not found, skipping syntax check" -ForegroundColor Yellow }
    }

    # Step 2: SelfTest execution
    if (-not $Quiet) { Write-Host "[STEP 2] Running SelfTest harness..." -ForegroundColor Yellow }
    $testArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $DevScript, '-SelfTest')
    $result = & powershell.exe @testArgs 2>&1
    $exitCode = $LASTEXITCODE
    if (-not $exitCode) { $exitCode = 0 }

    if ($exitCode -ne 0) {
        Write-Host "[STEP 2] ❌ SelfTest failed with exit code $exitCode" -ForegroundColor Red
        if ($result) { $result | ForEach-Object { Write-Host $_ -ForegroundColor Red } }
        throw "SelfTest validation failed"
    }

    # Parse results
    $summaryLine = $result | Where-Object { $_ -match 'SelfTest (PASS|FAIL):' } | Select-Object -Last 1
    $timingLine = $result | Where-Object { $_ -match 'Execution time:' } | Select-Object -Last 1
    $reportLine = $result | Where-Object { $_ -match 'TestReport-.*\.json$' } | Select-Object -Last 1

    if ($summaryLine -match 'SelfTest PASS: (\d+)/(\d+) tests passed.*?(\d+) skipped') {
        $passed = [int]$matches[1]
        $total = [int]$matches[2]
        $skipped = [int]$matches[3]
        
        if ($FailOnSkipped -and $skipped -gt 0) {
            Write-Host "[STEP 2] ❌ SelfTest failed: $skipped tests skipped (FailOnSkipped enabled)" -ForegroundColor Red
            throw "Build validation failed due to skipped tests"
        }
        
        if (-not $Quiet) { 
            Write-Host "[STEP 2] ✅ SelfTest passed: $passed/$total tests" -ForegroundColor Green
            if ($skipped -gt 0) { Write-Host "         ⚠️ $skipped tests skipped" -ForegroundColor Yellow }
            if ($timingLine) { Write-Host "         $timingLine" -ForegroundColor Gray }
        }
    } else {
        Write-Host "[STEP 2] ❌ Could not parse SelfTest results" -ForegroundColor Red
        throw "SelfTest result parsing failed"
    }

    # Step 3: Report validation
    if ($reportLine -and (Test-Path $reportLine)) {
        if (-not $Quiet) { Write-Host "[STEP 3] ✅ JSON report generated: $(Split-Path -Leaf $reportLine)" -ForegroundColor Green }
    } else {
        Write-Host "[STEP 3] ⚠️ JSON report not found or inaccessible" -ForegroundColor Yellow
    }

    # Success summary
    if (-not $Quiet) {
        Write-Host "" 
        Write-Host "=== BUILD VALIDATION PASSED ===" -ForegroundColor Green
        Write-Host "Dev script is ready for promotion to stable." -ForegroundColor Green
    } else {
        Write-Host "BUILD VALIDATION PASSED" -ForegroundColor Green
    }

    exit 0

} catch {
    Write-Host "" -ForegroundColor Red
    Write-Host "=== BUILD VALIDATION FAILED ===" -ForegroundColor Red
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
