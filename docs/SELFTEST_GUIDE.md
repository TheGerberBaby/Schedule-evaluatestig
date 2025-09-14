# SelfTest Developer Guide

## Overview

The SelfTest harness provides comprehensive validation for the EvaluateStigScheduler development script. It runs deterministic, offline tests covering core functionality including PowerShell parsing, parameter discovery, file staging, command quoting, and scheduler API integration.

## Quick Reference

### Basic Usage
```powershell
# Direct execution
powershell -NoProfile -ExecutionPolicy Bypass -File .\src\EvaluateStigScheduler_dev.ps1 -SelfTest

# Test runner (recommended)
.\src\scripts\Run-SelfTest.ps1

# Quiet mode for automation
.\src\scripts\Run-SelfTest.ps1 -Quiet

# GUI access
# Press F9 or click "SelfTest" button in Review tab
```

### Report Analysis
```powershell
# View latest report
.\src\scripts\View-TestReport.ps1

# View with details
.\src\scripts\View-TestReport.ps1 -ShowDetails

# View specific report
.\src\scripts\View-TestReport.ps1 -ReportPath "TestReport-20250912_050324.json"

# Raw JSON output
.\src\scripts\View-TestReport.ps1 -Raw
```

### Build Integration
```powershell
# Full validation pipeline
.\build\validate.ps1

# Strict mode (fail on skipped tests)
.\build\validate.ps1 -FailOnSkipped -Quiet
```

## Test Coverage Details

### T0: StaticParse
**Purpose:** Validates PowerShell AST parsing of the current script file.
**Expected:** Zero parse errors, token count > 15,000.
**Failure Modes:** Syntax errors, malformed PowerShell code.

### T1: ParamParse
**Purpose:** Tests parameter discovery using a synthetic script with diverse parameter types.
**Expected:** At least 3 parameters detected via AST parsing.
**Failure Modes:** AST parameter extraction failure, insufficient parameter diversity.

### T2: StageSingle
**Purpose:** Validates single-file staging with `IncludeDirectory=OFF`.
**Expected:** Exactly 1 file staged, direct action on staged file.
**Failure Modes:** Staging failure, incorrect file count, wrong action type.

### T3: StageRecursive
**Purpose:** Tests recursive directory staging with helper files and `.esstageignore`.
**Expected:** Multiple files staged (typically 5), runner script action.
**Failure Modes:** Recursive staging failure, ignore file not respected, wrong action type.

### T4: ZipOrFallback
**Purpose:** Validates staging mode detection and file counting.
**Expected:** Non-empty staging directory, correct mode detection.
**Failure Modes:** Empty staging directory, mode detection failure.

### T5: QuoteBuild
**Purpose:** Tests command line quoting with complex paths and arguments.
**Expected:** Proper `-ExecutionPolicy Bypass` and `-File` with quoted script path.
**Failure Modes:** Incorrect quoting, missing required flags, malformed command line.

### T6: TaskDryRun (Optional)
**Purpose:** Validates scheduler API by registering/unregistering a disabled test task.
**Expected:** Successful task registration and cleanup (admin only).
**Failure Modes:** Scheduler API errors, permission issues, cleanup failure.
**Note:** Gracefully skipped when not running as administrator.

## Output Formats

### Console Output
```
[SELFTEST] Starting comprehensive validation...
[SELFTEST] Timestamp: 2025-09-12 01:03:24
[T0] StaticParse: Parsing current script with AST...
[T0] PASS: AST parsed successfully, 16194 tokens, 0 errors
...
[SELFTEST] SelfTest PASS: 6/7 tests passed (1 skipped)
[SELFTEST] Execution time: 1.06s
```

### JSON Report Structure
```json
{
  "timestamp": "2025-09-12T05:05:14.5896602Z",
  "scriptPath": "C:\\...\\EvaluateStigScheduler_dev.ps1",
  "overallResult": "PASS",
  "summary": {
    "total": 7,
    "passed": 6,
    "failed": 0,
    "skipped": 1
  },
  "tests": [
    {
      "name": "T0_StaticParse",
      "status": "PASS",
      "details": "AST parsed successfully, 16194 tokens, 0 errors"
    }
  ]
}
```

## Integration Patterns

### CI/CD Pipeline
```yaml
# Example GitHub Actions step
- name: Validate PowerShell Script
  run: |
    powershell -NoProfile -ExecutionPolicy Bypass -File .\build\validate.ps1 -Quiet
  shell: pwsh
```

### Pre-commit Hook
```powershell
# .git/hooks/pre-commit (Windows)
powershell -NoProfile -ExecutionPolicy Bypass -File .\src\scripts\Run-SelfTest.ps1 -Quiet
if ($LASTEXITCODE -ne 0) { exit 1 }
```

### Development Workflow
1. Make changes to `EvaluateStigScheduler_dev.ps1`
2. Run `.\src\scripts\Run-SelfTest.ps1` to validate changes
3. Review detailed report with `.\src\scripts\View-TestReport.ps1 -ShowDetails`
4. Run full validation with `.\build\validate.ps1` before promotion
5. Promote to stable script after validation passes

## Troubleshooting

### Common Issues

**T6 Always Skipped**
- Expected when not running as administrator
- Use `Run as Administrator` to enable scheduler API tests
- Not a failure condition in normal development

**Staging Tests Fail**
- Check temp directory permissions
- Verify PowerShell execution policy allows script creation
- Ensure sufficient disk space in `$env:TEMP`

**AST Parse Errors**
- Review recent syntax changes
- Check for unmatched brackets, quotes, or parentheses
- Validate PowerShell 5.1 compatibility

**Performance Issues**
- Normal execution time: 0.8-1.2 seconds
- Slow performance may indicate temp directory issues
- Check antivirus real-time scanning exclusions

### Debug Mode
```powershell
# Enable verbose output for debugging
$VerbosePreference = 'Continue'
.\src\scripts\Run-SelfTest.ps1
```

## Best Practices

1. **Run Before Commits:** Always validate changes with SelfTest before committing
2. **Monitor Reports:** Review JSON reports for performance trends and failure patterns
3. **Admin Testing:** Periodically run with admin privileges to validate T6
4. **Automation:** Integrate with build pipelines for continuous validation
5. **Documentation:** Update test expectations when adding new functionality

## Extending SelfTest

### Adding New Tests
1. Add test logic to `Invoke-SelfTest` function
2. Follow naming convention: `T#_TestName`
3. Use consistent result structure: `@{ name = ''; status = ''; details = '' }`
4. Update documentation and expected counts
5. Test both success and failure scenarios

### Custom Validation
```powershell
# Example custom test addition
$t7 = @{ name = 'T7_CustomTest'; status = 'FAIL'; details = '' }
try {
    # Your test logic here
    $t7.status = 'PASS'
    $t7.details = 'Custom validation successful'
} catch {
    $t7.details = "Custom test failed: $($_.Exception.Message)"
}
$tests += $t7
```

This guide provides comprehensive coverage for developers working with the SelfTest harness and integrating it into development workflows.
