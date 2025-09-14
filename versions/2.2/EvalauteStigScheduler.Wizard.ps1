#requires -Version 5.1
<#!
EvalauteStigScheduler.Wizard.ps1 (v2)

Purpose: Domain-specific WinForms wizard for EvalauteStigScheduler.ps1
- No changes to your existing scheduler script
- Reads the variable block and pre-fills UI
- Builds a temporary working copy with your selections and runs it
- Supports Register and Unregister flows
- Modern WinForms look, PowerShell 5.1 only, no compiled code

Usage:
  powershell -NoProfile -ExecutionPolicy Bypass -File .\EvalauteStigScheduler.Wizard.ps1
!#>

param(
  [string]$SchedulerPath = (Join-Path -Path $PSScriptRoot -ChildPath 'EvalauteStigScheduler.ps1')
)

# WinForms
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$font = New-Object System.Drawing.Font('Segoe UI', 9)
$bold = New-Object System.Drawing.Font('Segoe UI Semibold', 9)
$mono = New-Object System.Drawing.Font('Consolas', 10)

# Helpers
function Show-Err([string]$msg){ [System.Windows.Forms.MessageBox]::Show($msg,'Error','OK','Error') | Out-Null }
function Show-Info([string]$msg){ [System.Windows.Forms.MessageBox]::Show($msg,'Info','OK','Information') | Out-Null }

function Read-Text([string]$path){ try { [IO.File]::ReadAllText($path) } catch { $null } }
function Write-Text([string]$path, [string]$text){ [IO.File]::WriteAllText($path, $text, [Text.Encoding]::UTF8) }

# Parse simple PowerShell assignment: $Name = 'value' or "value"
function Get-VariableValue {
  param(
    [string]$Text,
    [string]$VarName
  )
  # Match either $VarName = value OR $script:VarName = value
  $safe = [Regex]::Escape($VarName)
  $regex = "(?m)^\s*`$(?:script:)?$safe\s*=\s*(.+)$"
  $m = [Regex]::Match($Text, $regex)
  if (-not $m.Success) { return $null }
  $rhs = $m.Groups[1].Value.Trim()
  # Strip comments
  if ($rhs -match '^(.*?)(\s*#.*)$') { $rhs = $Matches[1].Trim() }
  # Remove quotes if present
  if (($rhs.StartsWith("'") -and $rhs.EndsWith("'")) -or ($rhs.StartsWith('"') -and $rhs.EndsWith('"'))) {
    return $rhs.Substring(1, $rhs.Length-2)
  }
  # Booleans and numbers as-is
  return $rhs
}

function Set-VarValue {
  param(
    [string]$Text,
    [string]$VarName,
    [object]$Value
  )
  # Render value for PowerShell
  $render = {
    param($v)
    if ($v -is [string]) {
      # Escape embedded quotes
      "'" + ($v -replace "'", "''") + "'"
    } elseif ($v -is [bool]) {
      if ($v) { '$true' } else { '$false' }
    } elseif ($v -is [datetime]) {
      # Persist as Get-Date literal
      "[datetime]::ParseExact('" + $v.ToString('yyyy-MM-dd HH:mm:ss') + "','yyyy-MM-dd HH:mm:ss',$null)"
    } else {
      [string]$v
    }
  }.Invoke($Value)

  # Replace first occurrence of either $VarName = ... OR $script:VarName = ...
  $safe = [Regex]::Escape($VarName)
  $regex = "(?m)^(\s*`$(?:script:)?$safe\s*=\s*)(.+)$"
  # Replace ALL occurrences to also update defaults block (not only GUI block)
  $newText = [Regex]::Replace($Text, $regex, { param($m) $m.Groups[1].Value + $render })
  return $newText
}

# Discover parameters for an external script (generic support)
function Discover-Parameters {
  param([string]$Path)
  try {
    $resolved = (Resolve-Path -Path $Path -ErrorAction Stop).ProviderPath
    $cmd = Get-Command -ErrorAction Stop -CommandType ExternalScript $resolved
  } catch { return @() }
  $params = @()
  foreach ($p in $cmd.Parameters.Values) {
    $validateSet = $null
    foreach ($attr in $p.Attributes) {
      if ($attr -and $attr.TypeId -and $attr.TypeId.Name -eq 'ValidateSetAttribute') { $validateSet = @($attr.ValidValues) }
    }
    $isMandatory = $false
    foreach ($attr in $p.Attributes) {
      if ($attr -and $attr.TypeId -and $attr.TypeId.Name -eq 'ParameterAttribute') { if ($attr.Mandatory) { $isMandatory = $true } }
    }
    $params += [pscustomobject]@{
      Name        = $p.Name
      Aliases     = @($p.Aliases)
      Type        = $p.ParameterType
      ValidateSet = $validateSet
      IsMandatory = [bool]$isMandatory
    }
  }
  $params | Sort-Object -Property @{Expression='IsMandatory';Descending=$true}, Name
}

# Show a simple dialog to build CLI from discovered parameters
function Show-ParamBuilder {
  param([string]$ScriptPath)
  $ps = Discover-Parameters -Path $ScriptPath
  if (-not $ps -or $ps.Count -eq 0) { Show-Err 'No parameters discovered for this script.'; return $null }

  $f = New-Object System.Windows.Forms.Form
  $f.Text = 'Build CLI Arguments'
  $f.Size = New-Object System.Drawing.Size(620, 520)
  $f.StartPosition = 'CenterParent'
  $f.Font = $font

  $pnl = New-Object System.Windows.Forms.Panel
  $pnl.Dock = 'Fill'; $pnl.AutoScroll = $true; $f.Controls.Add($pnl)

  $y2 = 10
  $controls = @{}
  foreach ($pi in $ps) {
    $lbl = New-Object System.Windows.Forms.Label; $lbl.Text = (if($pi.IsMandatory){"* $($pi.Name)"}else{$pi.Name}); $lbl.Location = New-Object System.Drawing.Point(10,$y2); $lbl.Size = New-Object System.Drawing.Size(560,20); $pnl.Controls.Add($lbl); $y2+=20
    $typeName = $pi.Type.FullName
    $ctrl = $null
    if ($typeName -eq 'System.Management.Automation.SwitchParameter') {
      $ctrl = New-Object System.Windows.Forms.CheckBox; $ctrl.Text='Enable'; $ctrl.Location=New-Object System.Drawing.Point(10,$y2)
    } elseif ($pi.ValidateSet -and $pi.ValidateSet.Count -gt 0) {
      $ctrl = New-Object System.Windows.Forms.ComboBox; $ctrl.Location=New-Object System.Drawing.Point(10,$y2); $ctrl.Size=New-Object System.Drawing.Size(480,24); $ctrl.DropDownStyle='DropDownList'; $null=$ctrl.Items.AddRange([object[]]$pi.ValidateSet); if($pi.IsMandatory -and $ctrl.Items.Count -gt 0){$ctrl.SelectedIndex=0}
    } elseif ($typeName -in 'System.Int32','System.Int64') {
      $ctrl = New-Object System.Windows.Forms.NumericUpDown; $ctrl.Location=New-Object System.Drawing.Point(10,$y2); $ctrl.Size=New-Object System.Drawing.Size(160,24)
    } elseif ($typeName -in 'System.Double','System.Decimal','System.Single') {
      $ctrl = New-Object System.Windows.Forms.NumericUpDown; $ctrl.Location=New-Object System.Drawing.Point(10,$y2); $ctrl.Size=New-Object System.Drawing.Size(180,24); $ctrl.DecimalPlaces=2
    } elseif ($typeName -eq 'System.DateTime') {
      $ctrl = New-Object System.Windows.Forms.DateTimePicker; $ctrl.Location=New-Object System.Drawing.Point(10,$y2); $ctrl.Size=New-Object System.Drawing.Size(220,24); $ctrl.Format='Custom'; $ctrl.CustomFormat='yyyy-MM-dd HH:mm:ss'; $ctrl.ShowUpDown=$true
    } else {
      $ctrl = New-Object System.Windows.Forms.TextBox; $ctrl.Location=New-Object System.Drawing.Point(10,$y2); $ctrl.Size=New-Object System.Drawing.Size(560,24)
    }
    $pnl.Controls.Add($ctrl)
    $controls[$pi.Name] = [pscustomobject]@{ Control=$ctrl; Meta=$pi }
    $y2 += ($ctrl.Height + 10)
  }

  $btnOK = New-Object System.Windows.Forms.Button; $btnOK.Text='Insert'; $btnOK.Location=New-Object System.Drawing.Point(380, $f.ClientSize.Height-50); $btnOK.Size=New-Object System.Drawing.Size(90,28); $btnOK.Anchor='Bottom,Right'; $f.Controls.Add($btnOK)
  $btnCancel = New-Object System.Windows.Forms.Button; $btnCancel.Text='Cancel'; $btnCancel.Location=New-Object System.Drawing.Point(480, $f.ClientSize.Height-50); $btnCancel.Size=New-Object System.Drawing.Size(90,28); $btnCancel.Anchor='Bottom,Right'; $f.Controls.Add($btnCancel)

  $result = $null
  $btnOK.Add_Click({ $result = 'OK'; $f.Close() })
  $btnCancel.Add_Click({ $result = 'Cancel'; $f.Close() })
  [void]$f.ShowDialog()
  if ($result -ne 'OK') { return $null }

  # Build CLI string
  $parts = @()
  foreach ($entry in $controls.GetEnumerator()) {
    $name = $entry.Key; $ctrl = $entry.Value.Control; $meta = $entry.Value.Meta; $typeName = $meta.Type.FullName
    if ($typeName -eq 'System.Management.Automation.SwitchParameter') {
      if ($ctrl.Checked) { $parts += ('-' + $name) }
    } elseif ($meta.ValidateSet -and $meta.ValidateSet.Count -gt 0) {
      if ($ctrl.SelectedItem) { $parts += ('-' + $name + ' ' + ('"{0}"' -f [string]$ctrl.SelectedItem)) }
    } elseif ($typeName -in 'System.Int32','System.Int64','System.Double','System.Decimal','System.Single') {
      $parts += ('-' + $name + ' ' + [string]$ctrl.Value)
    } elseif ($typeName -eq 'System.DateTime') {
      $parts += ('-' + $name + ' ' + ('"{0}"' -f ([datetime]$ctrl.Value).ToString('yyyy-MM-dd HH:mm:ss')))
    } elseif ($typeName -eq 'System.Boolean') {
      $parts += ('-' + $name + ' ' + ([bool]([string]$ctrl.Text)))
    } else {
      $t = [string]$ctrl.Text; if ($t -ne '') { $parts += ('-' + $name + ' ' + ('"{0}"' -f $t)) }
    }
  }
  return ($parts -join ' ')
}

function New-TempScheduler {
  param(
    [string]$OriginalPath,
    [hashtable]$Vals
  )
  $src = Read-Text $OriginalPath
  if (-not $src) { throw "Failed to read $OriginalPath" }

  foreach ($k in $Vals.Keys) {
    $src = Set-VarValue -Text $src -VarName $k -Value $Vals[$k]
  }

  $fileName = "EvalauteStigScheduler.GUI.run_" + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.ps1'
  $dst = Join-Path $env:TEMP $fileName
  Write-Text -path $dst -text $src
  return $dst
}

function Get-DefaultsFromScheduler {
  param([string]$Path)
  $text = Read-Text $Path
  if (-not $text) { return $null }
  return [pscustomobject]@{
    TaskName        = (Get-VariableValue -Text $text -VarName 'TaskName')
    TaskDescription = (Get-VariableValue -Text $text -VarName 'TaskDescription')
    ScriptPath      = (Get-VariableValue -Text $text -VarName 'ScriptPath')
    TriggerType     = (Get-VariableValue -Text $text -VarName 'TriggerType')
    StartTime       = (Get-VariableValue -Text $text -VarName 'StartTime')
    RandomDelayMin  = (Get-VariableValue -Text $text -VarName 'RandomDelayMin')
    RunAsSystem     = (Get-VariableValue -Text $text -VarName 'RunAsSystem')
    RunAsUser       = (Get-VariableValue -Text $text -VarName 'RunAsUser')
    RunWithHighest  = (Get-VariableValue -Text $text -VarName 'RunWithHighest')
    CliArguments    = (Get-VariableValue -Text $text -VarName 'CliArguments')
  }
}

# UI Controls
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Evaluate-STIG Scheduler - Wizard (PS 5.1) v2.2'
$form.Size = New-Object System.Drawing.Size(1100, 780)
$form.StartPosition = 'CenterScreen'
$form.Font = $font
$form.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#F5F6FA')
$form.AutoScaleMode = 'Dpi'

# Accent styling
$accent = [System.Drawing.ColorTranslator]::FromHtml('#2563EB')   # blue-600
$accentText = [System.Drawing.Color]::White
function Set-PrimaryStyle([System.Windows.Forms.Button]$b){
  $b.BackColor = $accent; $b.ForeColor = $accentText; $b.FlatStyle = 'Flat'; $b.FlatAppearance.BorderSize = 0
}

$header = New-Object System.Windows.Forms.Panel
$header.Dock = 'Top'; $header.Height = 58
$header.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#111827')
$form.Controls.Add($header)

$lblH = New-Object System.Windows.Forms.Label
$lblH.Text = 'Evaluate-STIG Scheduler'
$lblH.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 12)
$lblH.ForeColor = [System.Drawing.Color]::White
$lblH.Location = New-Object System.Drawing.Point(12, 12)
$lblH.AutoSize = $true
$header.Controls.Add($lblH)

$lblS = New-Object System.Windows.Forms.Label
$lblS.Text = 'Create/Update a Windows Scheduled Task to run Evaluate-STIG.ps1'
$lblS.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$lblS.ForeColor = [System.Drawing.Color]::White
$lblS.Location = New-Object System.Drawing.Point(12, 32)
$lblS.AutoSize = $true
$header.Controls.Add($lblS)

$main = New-Object System.Windows.Forms.SplitContainer
$main.Location = New-Object System.Drawing.Point(10, 70)
$main.Size = New-Object System.Drawing.Size(1070, 620)
$main.SplitterDistance = 560
$main.IsSplitterFixed = $false
$form.Controls.Add($main)

# Left panel uses a TabControl with Welcome and Configure tabs
$tabsLeft = New-Object System.Windows.Forms.TabControl
$tabsLeft.Dock = 'Fill'
$main.Panel1.Controls.Add($tabsLeft)

$tabLeftWelcome = New-Object System.Windows.Forms.TabPage
$tabLeftWelcome.Text = 'Welcome'
$tabsLeft.TabPages.Add($tabLeftWelcome)

$tabLeftConfig = New-Object System.Windows.Forms.TabPage
$tabLeftConfig.Text = 'Configure'
$tabsLeft.TabPages.Add($tabLeftConfig)

# Welcome tab content (instructions + initial inputs)
$welcomeLeft = New-Object System.Windows.Forms.Panel
$welcomeLeft.Dock = 'Fill'
$welcomeLeft.AutoScroll = $true
$welcomeLeft.BackColor = [System.Drawing.Color]::White
$welcomeLeft.Padding = New-Object System.Windows.Forms.Padding(16,24,16,16)
$tabLeftWelcome.Controls.Add($welcomeLeft)

$wy = 10
$lblW1 = New-Object System.Windows.Forms.Label; $lblW1.Text='Welcome'; $lblW1.Font=New-Object System.Drawing.Font('Segoe UI Semibold', 11); $lblW1.Location=New-Object System.Drawing.Point(10,$wy); $lblW1.AutoSize=$true; $welcomeLeft.Controls.Add($lblW1); $wy+=26
$rtWelcome = New-Object System.Windows.Forms.RichTextBox
$rtWelcome.ReadOnly = $true
$rtWelcome.BorderStyle = 'FixedSingle'
$rtWelcome.BackColor = [System.Drawing.Color]::White
$rtWelcome.Location = New-Object System.Drawing.Point(10,$wy)
$rtWelcome.Size = New-Object System.Drawing.Size(540,164)
$rtWelcome.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$rtWelcome.Text = @"
This wizard creates or updates a Windows Scheduled Task that runs Evaluate-STIG.ps1.

Step 1: Point to your Evaluate-STIG.ps1 and (optionally) paste CLI arguments, then click Next.
Step 2: Choose schedule (Once, Daily, or Weekly + specific days), start time, and account (Current User or SYSTEM).
Step 3: Click Register Task to create/update the task. Use Preview Command to see the exact command line.

Example CLI:
  -ScanType Unclassified -Output CKL,CKLB,CombinedCKL -OutputPath C:\Users\Public\Documents\STIG_Compliance
"@
$welcomeLeft.Controls.Add($rtWelcome); $wy+=174

$lblWSp = New-Object System.Windows.Forms.Label; $lblWSp.Text='Evaluate-STIG Script Path'; $lblWSp.Font=$bold; $lblWSp.Location=New-Object System.Drawing.Point(10,$wy); $lblWSp.AutoSize=$true; $welcomeLeft.Controls.Add($lblWSp); $wy+=22
$tbWelcomeCli = New-Object System.Windows.Forms.TextBox; $tbWelcomeCli.Location=New-Object System.Drawing.Point(10,$wy); $tbWelcomeCli.Size=New-Object System.Drawing.Size(420,28); $tbWelcomeCli.BorderStyle='FixedSingle'; $welcomeLeft.Controls.Add($tbWelcomeCli)
$btnWelcomeBrowse = New-Object System.Windows.Forms.Button; $btnWelcomeBrowse.Text='Browse...'; $btnWelcomeBrowse.Location=New-Object System.Drawing.Point(440,$wy); $btnWelcomeBrowse.Size=New-Object System.Drawing.Size(90,28); $welcomeLeft.Controls.Add($btnWelcomeBrowse); $wy+=36

$lblWArgs = New-Object System.Windows.Forms.Label; $lblWArgs.Text='CLI Arguments'; $lblWArgs.Font=$bold; $lblWArgs.Location=New-Object System.Drawing.Point(10,$wy); $lblWArgs.AutoSize=$true; $welcomeLeft.Controls.Add($lblWArgs); $wy+=22
$tbWelcomeArgs = New-Object System.Windows.Forms.TextBox; $tbWelcomeArgs.Location=New-Object System.Drawing.Point(10,$wy); $tbWelcomeArgs.Size=New-Object System.Drawing.Size(520,72); $tbWelcomeArgs.Multiline=$true; $tbWelcomeArgs.ScrollBars='Vertical'; $tbWelcomeArgs.BorderStyle='FixedSingle'; $welcomeLeft.Controls.Add($tbWelcomeArgs); $wy+=82

# Removed 'Build from Script…' button to simplify the Welcome screen
# Keep vertical rhythm tight
$wy += 10

# Placeholder (cue) for CLI Arguments
$script:PlaceholderArgs = '-OutputPath C:\\Users\\Public\\Documents   (Example: -OutputPath C:\\Users\\Public\\Documents -FileNamePrefix HostInfo)'
function Set-ArgsPlaceholder {
  if ([string]::IsNullOrWhiteSpace($tbWelcomeArgs.Text)) {
    $tbWelcomeArgs.ForeColor = [System.Drawing.Color]::Gray
    $tbWelcomeArgs.Text = $script:PlaceholderArgs
  }
}
function Clear-ArgsPlaceholderIfNeeded {
  if ($tbWelcomeArgs.Text -eq $script:PlaceholderArgs) {
    $tbWelcomeArgs.Text = ''
    $tbWelcomeArgs.ForeColor = [System.Drawing.Color]::Black
  }
}
Set-ArgsPlaceholder
$tbWelcomeArgs.Add_Enter({ Clear-ArgsPlaceholderIfNeeded })
$tbWelcomeArgs.Add_Leave({ if ([string]::IsNullOrWhiteSpace($tbWelcomeArgs.Text)) { Set-ArgsPlaceholder } })

# CLI Examples preset
# Removed Examples preset (dropdown and insert button) for a cleaner Welcome screen

$btnWelcomeNext = New-Object System.Windows.Forms.Button; $btnWelcomeNext.Text='Next >'; $btnWelcomeNext.Location=New-Object System.Drawing.Point(430,$wy); $btnWelcomeNext.Size=New-Object System.Drawing.Size(100,32); $welcomeLeft.Controls.Add($btnWelcomeNext)
Set-PrimaryStyle $btnWelcomeNext


# Config tab content container
$p = New-Object System.Windows.Forms.Panel
$p.Dock = 'Fill'
$p.AutoScroll = $true
$p.BackColor = [System.Drawing.Color]::White
$p.Padding = New-Object System.Windows.Forms.Padding(10)
$tabLeftConfig.Controls.Add($p)

$y = 10
function AddLabel($text){ $l = New-Object System.Windows.Forms.Label; $l.Text=$text; $l.Location=New-Object System.Drawing.Point(10,$script:y); $l.Size=New-Object System.Drawing.Size(520,22); $l.Font=$bold; $p.Controls.Add($l); $script:y+=26; return $l }
function AddText($w=520){ $t=New-Object System.Windows.Forms.TextBox; $t.Location=New-Object System.Drawing.Point(10,$script:y); $t.Size=New-Object System.Drawing.Size($w,28); $t.BorderStyle='FixedSingle'; $p.Controls.Add($t); $script:y+=36; return $t }
function AddMultiline($h=72){ $t=New-Object System.Windows.Forms.TextBox; $t.Location=New-Object System.Drawing.Point(10,$script:y); $t.Size=New-Object System.Drawing.Size(520,$h); $t.Multiline=$true; $t.ScrollBars='Vertical'; $t.BorderStyle='FixedSingle'; $p.Controls.Add($t); $script:y+=($h+14); return $t }
function AddButton($text,$x,$y2,$w=110,$h=30){ $b=New-Object System.Windows.Forms.Button; $b.Text=$text; $b.Location=New-Object System.Drawing.Point($x,$y2); $b.Size=New-Object System.Drawing.Size($w,$h); $b.FlatStyle='System'; $p.Controls.Add($b); return $b }
function AddCheck($text){ $c=New-Object System.Windows.Forms.CheckBox; $c.Text=$text; $c.Location=New-Object System.Drawing.Point(10,$script:y); $c.AutoSize=$true; $p.Controls.Add($c); $script:y+=28; return $c }
function AddNumeric(){ $n=New-Object System.Windows.Forms.NumericUpDown; $n.Location=New-Object System.Drawing.Point(10,$script:y); $n.Size=New-Object System.Drawing.Size(140,28); $n.Maximum=100000; $p.Controls.Add($n); $script:y+=36; return $n }
function AddTimePicker(){ $d=New-Object System.Windows.Forms.DateTimePicker; $d.Format='Custom'; $d.CustomFormat='yyyy-MM-dd HH:mm:ss'; $d.ShowUpDown=$true; $d.Location=New-Object System.Drawing.Point(10,$script:y); $d.Size=New-Object System.Drawing.Size(240,28); $p.Controls.Add($d); $script:y+=36; return $d }
function AddRadioGroup(){
  $panel = New-Object System.Windows.Forms.Panel; $panel.Location=New-Object System.Drawing.Point(10,$script:y); $panel.Size=New-Object System.Drawing.Size(540,36); $panel.Anchor='Top, Left, Right'; $p.Controls.Add($panel); $script:y+=46;
  $r1=New-Object System.Windows.Forms.RadioButton; $r1.Text='Once'; $r1.Location=New-Object System.Drawing.Point(0,6); $r1.AutoSize=$true; $panel.Controls.Add($r1)
  $r2=New-Object System.Windows.Forms.RadioButton; $r2.Text='Daily'; $r2.Location=New-Object System.Drawing.Point(90,6); $r2.AutoSize=$true; $panel.Controls.Add($r2)
  $r3=New-Object System.Windows.Forms.RadioButton; $r3.Text='Weekly'; $r3.Location=New-Object System.Drawing.Point(170,6); $r3.AutoSize=$true; $panel.Controls.Add($r3)
  return @($r1,$r2,$r3)
}

# Fields
AddLabel 'Scheduler Script (.ps1)'
$tbScheduler = AddText 380
$btnBrowseSched = AddButton 'Browse...' 400 ($y-32) 70 26

AddLabel 'Task Name'
$tbTask = AddText

AddLabel 'Description'
$tbDesc = AddMultiline 60

# Use the Welcome tab's script path as the single source of truth
# (Remove duplicate script path field from Configure tab)
$tbCli = $tbWelcomeCli

AddLabel 'Trigger Type'
$rad = AddRadioGroup
$rbOnce = $rad[0]; $rbDaily=$rad[1]; $rbWeekly=$rad[2]

AddLabel 'Start Time'
$dtStart = AddTimePicker

AddLabel 'Random Delay (minutes)'
$numDelay = AddNumeric

AddLabel 'Run As'
$gbRunAs = New-Object System.Windows.Forms.GroupBox; $gbRunAs.Text='Account Context'; $gbRunAs.Location=New-Object System.Drawing.Point(10,$y); $gbRunAs.Size=New-Object System.Drawing.Size(570,104); $gbRunAs.Anchor = 'Top, Left, Right'; $p.Controls.Add($gbRunAs); $y+=112
$rbUser = New-Object System.Windows.Forms.RadioButton; $rbUser.Text='Current User (interactive)'; $rbUser.Location=New-Object System.Drawing.Point(14,28); $rbUser.AutoSize=$true; $gbRunAs.Controls.Add($rbUser)
$rbSystem = New-Object System.Windows.Forms.RadioButton; $rbSystem.Text='SYSTEM (no popups)'; $rbSystem.Location=New-Object System.Drawing.Point(300,28); $rbSystem.AutoSize=$true; $gbRunAs.Controls.Add($rbSystem)

$cbHighest = AddCheck 'Run with highest privileges'

AddLabel 'RunAsUser (if Current User is selected)'
$tbRunAs = AddText

# CLI Arguments field lives on Welcome tab; keep a hidden mirror here for backward-compat
$tbArgs = New-Object System.Windows.Forms.TextBox; $tbArgs.Visible = $false; $tbArgs.Text = ''; $p.Controls.Add($tbArgs)

# Weekly day selection (visible when Weekly is chosen)
$panelWeekly = New-Object System.Windows.Forms.Panel; $panelWeekly.Location=New-Object System.Drawing.Point(10,$y); $panelWeekly.Size=New-Object System.Drawing.Size(520,60); $p.Controls.Add($panelWeekly); $y+=68
$lblWD = New-Object System.Windows.Forms.Label; $lblWD.Text='Weekly Days:'; $lblWD.Location=New-Object System.Drawing.Point(0,6); $lblWD.Size=New-Object System.Drawing.Size(90,22); $lblWD.Font=$bold; $panelWeekly.Controls.Add($lblWD)
$chkMon = New-Object System.Windows.Forms.CheckBox; $chkMon.Text='Mon'; $chkMon.Location=New-Object System.Drawing.Point(96,6); $panelWeekly.Controls.Add($chkMon)
$chkTue = New-Object System.Windows.Forms.CheckBox; $chkTue.Text='Tue'; $chkTue.Location=New-Object System.Drawing.Point(150,6); $panelWeekly.Controls.Add($chkTue)
$chkWed = New-Object System.Windows.Forms.CheckBox; $chkWed.Text='Wed'; $chkWed.Location=New-Object System.Drawing.Point(204,6); $panelWeekly.Controls.Add($chkWed)
$chkThu = New-Object System.Windows.Forms.CheckBox; $chkThu.Text='Thu'; $chkThu.Location=New-Object System.Drawing.Point(258,6); $panelWeekly.Controls.Add($chkThu)
$chkFri = New-Object System.Windows.Forms.CheckBox; $chkFri.Text='Fri'; $chkFri.Location=New-Object System.Drawing.Point(312,6); $panelWeekly.Controls.Add($chkFri)
$chkSat = New-Object System.Windows.Forms.CheckBox; $chkSat.Text='Sat'; $chkSat.Location=New-Object System.Drawing.Point(366,6); $panelWeekly.Controls.Add($chkSat)
$chkSun = New-Object System.Windows.Forms.CheckBox; $chkSun.Text='Sun'; $chkSun.Location=New-Object System.Drawing.Point(420,6); $panelWeekly.Controls.Add($chkSun)
$panelWeekly.Visible = $false

# Wire visibility based on trigger choice
$rbWeekly.Add_CheckedChanged({
  $panelWeekly.Visible = $rbWeekly.Checked
  if ($rbWeekly.Checked) {
    # If no days selected, default to today's day
    $any = $chkMon.Checked -or $chkTue.Checked -or $chkWed.Checked -or $chkThu.Checked -or $chkFri.Checked -or $chkSat.Checked -or $chkSun.Checked
    if (-not $any) {
      switch ([datetime]::Now.DayOfWeek) {
        'Monday'    { $chkMon.Checked = $true }
        'Tuesday'   { $chkTue.Checked = $true }
        'Wednesday' { $chkWed.Checked = $true }
        'Thursday'  { $chkThu.Checked = $true }
        'Friday'    { $chkFri.Checked = $true }
        'Saturday'  { $chkSat.Checked = $true }
        'Sunday'    { $chkSun.Checked = $true }
      }
    }
  }
})

# Right panel (output)
$right = New-Object System.Windows.Forms.Panel
$right.Dock='Fill'
$right.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#111827')
$main.Panel2.Controls.Add($right)

$rtb = New-Object System.Windows.Forms.RichTextBox
$rtb.Dock='Fill'
$rtb.Font=$mono
$rtb.BackColor=[System.Drawing.ColorTranslator]::FromHtml('#111827')
$rtb.ForeColor=[System.Drawing.ColorTranslator]::FromHtml('#D1D5DB')
$rtb.BorderStyle='None'
$rtb.ReadOnly=$true
$right.Controls.Add($rtb)

# Bottom buttons
$bottom = New-Object System.Windows.Forms.Panel; $bottom.Dock='Bottom'; $bottom.Height=56; $bottom.BackColor=[System.Drawing.ColorTranslator]::FromHtml('#F5F6FA'); $tabLeftConfig.Controls.Add($bottom)
$btnRegister = New-Object System.Windows.Forms.Button; $btnRegister.Text='Register Task'; $btnRegister.Location=New-Object System.Drawing.Point(10,10); $btnRegister.Size=New-Object System.Drawing.Size(140,34); $bottom.Controls.Add($btnRegister)
Set-PrimaryStyle $btnRegister
$btnUnregister = New-Object System.Windows.Forms.Button; $btnUnregister.Text='Unregister Task'; $btnUnregister.Location=New-Object System.Drawing.Point(160,10); $btnUnregister.Size=New-Object System.Drawing.Size(140,34); $bottom.Controls.Add($btnUnregister)
$btnPreview = New-Object System.Windows.Forms.Button; $btnPreview.Text='Preview Command'; $btnPreview.Location=New-Object System.Drawing.Point(310,10); $btnPreview.Size=New-Object System.Drawing.Size(150,34); $bottom.Controls.Add($btnPreview)
$btnRegAdmin = New-Object System.Windows.Forms.Button; $btnRegAdmin.Text='Register as Administrator'; $btnRegAdmin.Location=New-Object System.Drawing.Point(470,10); $btnRegAdmin.Size=New-Object System.Drawing.Size(180,34); $bottom.Controls.Add($btnRegAdmin)
$btnOpenTS = New-Object System.Windows.Forms.Button; $btnOpenTS.Text='Open Task Scheduler'; $btnOpenTS.Location=New-Object System.Drawing.Point(660,10); $btnOpenTS.Size=New-Object System.Drawing.Size(160,34); $bottom.Controls.Add($btnOpenTS)
$btnSaveLog = New-Object System.Windows.Forms.Button; $btnSaveLog.Text='Save Log...'; $btnSaveLog.Location=New-Object System.Drawing.Point(830,10); $btnSaveLog.Size=New-Object System.Drawing.Size(120,34); $bottom.Controls.Add($btnSaveLog)

# State
$job = $null
$timer = New-Object System.Windows.Forms.Timer; $timer.Interval = 400

function AppendLog($text) { $rtb.AppendText($text); $rtb.ScrollToCaret() }

function Get-DefaultsUI {
  if (-not (Test-Path $SchedulerPath)) { return }
  $tbScheduler.Text = $SchedulerPath
  $d = Get-DefaultsFromScheduler -Path $SchedulerPath
  if (-not $d) { return }
  if ($d.TaskName) { $tbTask.Text = $d.TaskName }
  if ($d.TaskDescription) { $tbDesc.Text = $d.TaskDescription }
  if ($d.ScriptPath) { $tbCli.Text = $d.ScriptPath }
  switch ($d.TriggerType) { 'Daily' { $rbDaily.Checked=$true } Default { $rbOnce.Checked=$true } }
  if ($d.StartTime) {
    try {
      # Try to parse as DateTime, else keep now+1
      $dtStart.Value = [datetime]::Parse($d.StartTime)
    } catch { $dtStart.Value = (Get-Date).AddMinutes(1) }
  } else { $dtStart.Value = (Get-Date).AddMinutes(1) }
  if ($d.RandomDelayMin) { try { $numDelay.Value = [decimal]$d.RandomDelayMin } catch {} }
  if ($d.RunAsSystem -match 'true') { $rbSystem.Checked=$true } else { $rbUser.Checked=$true }
  if ($d.RunWithHighest -match 'true') { $cbHighest.Checked=$true } else { $cbHighest.Checked=$false }
  if ($d.RunAsUser) { $tbRunAs.Text = $d.RunAsUser } else { $tbRunAs.Text = "$env:USERDOMAIN\$env:USERNAME" }
  if ($d.CliArguments) { $tbArgs.Text = $d.CliArguments }
}

function Get-SelectedValues {
  $vals = @{}
  $vals['TaskName']        = $tbTask.Text
  $vals['TaskDescription'] = $tbDesc.Text
  $vals['ScriptPath']      = $tbCli.Text
  if ($rbWeekly.Checked) { $vals['TriggerType'] = 'Weekly' }
  elseif ($rbDaily.Checked) { $vals['TriggerType'] = 'Daily' }
  else { $vals['TriggerType'] = 'Once' }
  $vals['StartTime']       = $dtStart.Value
  $vals['RandomDelayMin']  = [int]$numDelay.Value
  $vals['RunAsSystem']     = [bool]$rbSystem.Checked
  $vals['RunAsUser']       = if ($rbSystem.Checked) { "$env:USERDOMAIN\$env:USERNAME" } else { $tbRunAs.Text }
  $vals['RunWithHighest']  = [bool]$cbHighest.Checked
  # Do not treat placeholder as real CLI input
  $vals['CliArguments']    = if ($tbWelcomeArgs -and ($null -ne $tbWelcomeArgs.Text) -and ($tbWelcomeArgs.Text -ne $script:PlaceholderArgs)) { $tbWelcomeArgs.Text } else { $tbArgs.Text }
  if ($rbWeekly.Checked) {
    $days = @()
    if ($chkMon.Checked) { $days += 'Monday' }
    if ($chkTue.Checked) { $days += 'Tuesday' }
    if ($chkWed.Checked) { $days += 'Wednesday' }
    if ($chkThu.Checked) { $days += 'Thursday' }
    if ($chkFri.Checked) { $days += 'Friday' }
    if ($chkSat.Checked) { $days += 'Saturday' }
    if ($chkSun.Checked) { $days += 'Sunday' }
    $vals['WeeklyDays'] = ($days -join ',')
  }
  return $vals
}

function Get-PreviewCommand {
  param([hashtable]$vals)
  $sp = $vals['ScriptPath']
  $cliArgs = $vals['CliArguments']
  if ([string]::IsNullOrWhiteSpace($cliArgs)) {
    return "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$sp`""
  } else {
    return "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$sp`" $cliArgs"
  }
}

function Invoke-Scheduler {
  param(
    [bool]$Unregister,
    [bool]$ForceElevated = $false
  )
  # Sync Welcome tab values into Config fields if Config fields are empty
  if ([string]::IsNullOrWhiteSpace($tbCli.Text) -and $tbWelcomeCli -and -not [string]::IsNullOrWhiteSpace($tbWelcomeCli.Text)) {
    $tbCli.Text = $tbWelcomeCli.Text
  }
  if (($tbArgs -and [string]::IsNullOrWhiteSpace($tbArgs.Text)) -and ($tbWelcomeArgs -and -not [string]::IsNullOrWhiteSpace($tbWelcomeArgs.Text))) {
    $tbArgs.Text = $tbWelcomeArgs.Text
  }
  if (-not (Test-Path $tbCli.Text)) { Show-Err 'Evaluate-STIG script path is invalid.'; return }

  # If running as SYSTEM, avoid user-profile / OneDrive paths which SYSTEM cannot access reliably
  if ($rbSystem.Checked -and $tbCli.Text) {
    try {
      $pathNorm = [IO.Path]::GetFullPath($tbCli.Text)
      $isUserOrOneDrive = $false
      if ($env:OneDrive -and $pathNorm.StartsWith($env:OneDrive, [StringComparison]::OrdinalIgnoreCase)) { $isUserOrOneDrive = $true }
      elseif ($env:UserProfile -and $pathNorm.StartsWith($env:UserProfile, [StringComparison]::OrdinalIgnoreCase)) { $isUserOrOneDrive = $true }
      if ($isUserOrOneDrive) {
        $destDir = Join-Path $env:ProgramData 'EvaluateStigScheduler\Scripts'
        if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
        $destPath = Join-Path $destDir (Split-Path $pathNorm -Leaf)
        Copy-Item -LiteralPath $pathNorm -Destination $destPath -Force
        $tbCli.Text = $destPath
        AppendLog ("Notice: Script was copied to a SYSTEM-accessible path: {0}\n" -f $destPath)
      }
    } catch { AppendLog ("Warning: Could not normalize/copy script for SYSTEM context: {0}\n" -f $_.Exception.Message) }
  }
  if ([string]::IsNullOrWhiteSpace($tbTask.Text)) { Show-Err 'Task Name is required.'; return }

  # Prepare MinimalScheduler invocation
  $msPath = Join-Path $PSScriptRoot 'MinimalScheduler.ps1'
  if (-not (Test-Path -LiteralPath $msPath)) { Show-Err "MinimalScheduler.ps1 not found at $msPath"; return }

  $statusText = if ($Unregister) { 'Unregister' } else { 'Register' }
  AppendLog ("\n=== Running scheduler ({0}) ===\n" -f $statusText)

  # Build CLI for MinimalScheduler
  $tn = ($tbTask.Text).Trim()
  $td = ($tbDesc.Text).Trim()
  $tt = if ($rbWeekly.Checked) { 'Weekly' } elseif ($rbDaily.Checked) { 'Daily' } else { 'Once' }
  $st = ($dtStart.Value.ToString('yyyy-MM-dd HH:mm:ss')).Trim()
  $rd = [int]$numDelay.Value
  $weeklyDays = @()
  if ($rbWeekly.Checked) {
    if ($chkMon.Checked) { $weeklyDays += 'Monday' }
    if ($chkTue.Checked) { $weeklyDays += 'Tuesday' }
    if ($chkWed.Checked) { $weeklyDays += 'Wednesday' }
    if ($chkThu.Checked) { $weeklyDays += 'Thursday' }
    if ($chkFri.Checked) { $weeklyDays += 'Friday' }
    if ($chkSat.Checked) { $weeklyDays += 'Saturday' }
    if ($chkSun.Checked) { $weeklyDays += 'Sunday' }
  }
  $sys = $rbSystem.Checked
  $hi  = $cbHighest.Checked
  $ru  = ($tbRunAs.Text).Trim()
  $sp  = ([IO.Path]::GetFullPath($tbCli.Text)).Trim()
  $cli = ($tbArgs.Text).Trim()

  # Guard: Weekly must have at least one day selected
  if ($tt -eq 'Weekly' -and ($weeklyDays.Count -eq 0)) {
    Show-Err 'Please select at least one day for Weekly scheduling.'
    return
  }

  # Build a safe argument list for powershell.exe -File MinimalScheduler.ps1 ...
  $argsParts = @()
  if ($Unregister) {
    $argsParts += ('-Unregister')
  }
  $argsParts += @('-TaskName', $tn)
  if ($td) { $argsParts += @('-TaskDescription', $td) }
  $argsParts += @('-TriggerType', $tt)
  $argsParts += @('-StartTime', $st)
  if ($rd -gt 0) { $argsParts += @('-RandomDelayMin', $rd) }
  if ($weeklyDays.Count -gt 0) {
    foreach ($d in $weeklyDays) { $argsParts += @('-WeeklyDays', $d) }
  }
  if ($sys) { $argsParts += '-RunAsSystem' } else { if ($ru) { $argsParts += @('-RunAsUser', $ru) } }
  if ($hi) { $argsParts += '-RunWithHighest' }
  $argsParts += @('-ScriptPath', $sp)
  if ($cli) { $argsParts += @('-CliArguments', $cli) }

  $msArgList = @('-NoProfile','-ExecutionPolicy','Bypass','-File', $msPath) + $argsParts
  $pretty = @('powershell.exe') + ($msArgList | ForEach-Object { $s = [string]$_; if($s -match '\s') { '"' + $s + '"' } else { $s } })
  AppendLog ([string]("Command: {0}\n" -f ($pretty -join ' ')))
  
  # Elevation-aware: if not admin and attempting SYSTEM or Highest, request elevation
  try {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  } catch { $isAdmin = $false }
  $needsElevation = ($rbSystem.Checked -or $cbHighest.Checked -or $ForceElevated)
  if (-not $isAdmin -and $needsElevation -and -not $Unregister) {
    AppendLog "Requesting elevation to register the task...\n"
    try {
      $psExe = (Get-Command powershell.exe).Source
      $argList = @('-NoProfile','-NoExit','-ExecutionPolicy','Bypass','-File', $msPath) + $argsParts
      Start-Process -FilePath $psExe -ArgumentList $argList -Verb RunAs | Out-Null
      AppendLog "Launched elevated PowerShell to register the task.\n"
    } catch {
      Show-Err ("Failed to launch elevated process: {0}" -f $_.Exception.Message)
    }
    return
  }
  $script:job = Start-Job -Name 'SchedulerRun' -ScriptBlock {
    param($argList)
    try {
      $psExe = (Get-Command powershell.exe).Source
      & $psExe @argList 2>&1 | ForEach-Object { $_ | Out-String }
    } catch { "FATAL: $($_.Exception.Message)" }
  } -ArgumentList (,$msArgList)
  $timer.Start()
}

# Events
$btnBrowseSched.Add_Click({ $ofd=New-Object System.Windows.Forms.OpenFileDialog; $ofd.Filter='PowerShell (*.ps1)|*.ps1|All files (*.*)|*.*'; if($ofd.ShowDialog() -eq 'OK'){ $tbScheduler.Text=$ofd.FileName; $SchedulerPath=$ofd.FileName; Get-DefaultsUI } })
$btnWelcomeBrowse.Add_Click({ $ofd=New-Object System.Windows.Forms.OpenFileDialog; $ofd.Filter='PowerShell (*.ps1)|*.ps1|All files (*.*)|*.*'; if($ofd.ShowDialog() -eq 'OK'){ $tbWelcomeCli.Text=$ofd.FileName } })

$btnRegister.Add_Click({ Invoke-Scheduler -Unregister:$false })
$btnRegAdmin.Add_Click({ Invoke-Scheduler -Unregister:$false -ForceElevated:$true })
$btnUnregister.Add_Click({ Invoke-Scheduler -Unregister:$true })
$btnPreview.Add_Click({ $pv = Get-PreviewCommand -vals (Get-SelectedValues); Show-Info $pv })
$btnOpenTS.Add_Click({ Start-Process taskschd.msc })
$btnSaveLog.Text = 'Save Log...'
$btnSaveLog.Add_Click({ $sfd=New-Object System.Windows.Forms.SaveFileDialog; $sfd.Filter='Text (*.txt)|*.txt|All files (*.*)|*.*'; $sfd.FileName='SchedulerLog_'+(Get-Date -Format 'yyyyMMdd_HHmmss')+'.txt'; if($sfd.ShowDialog() -eq 'OK'){ try { $rtb.Text | Out-File -FilePath $sfd.FileName -Encoding utf8 -Force } catch { Show-Err $_.Exception.Message } } })

# Next button copies welcome inputs into config fields and switches tab
$btnWelcomeNext.Add_Click({ if($tbWelcomeCli.Text){ $tbCli.Text = $tbWelcomeCli.Text } ; $tbArgs.Text = $tbWelcomeArgs.Text; $tabsLeft.SelectedTab = $tabLeftConfig })


# Event: Build-from-script opens parameter builder and inserts CLI
$btnBuildArgs.Add_Click({
  $path = $tbWelcomeCli.Text
  if (-not (Test-Path -LiteralPath $path)) { Show-Err 'Select a valid script first.'; return }
  $cli = Show-ParamBuilder -ScriptPath $path
  if ($cli) {
    $tbWelcomeArgs.ForeColor = [System.Drawing.Color]::Black
    $tbWelcomeArgs.Text = $cli
  }
})

# Removed obsolete examples dropdown/insert block (previously referenced $cbExamples and $btnInsertEx)

$timer.Add_Tick({ if($script:job){ try { $d = Receive-Job -Job $script:job -Keep -ErrorAction SilentlyContinue; if($d){ foreach($x in @($d)){ AppendLog ([string]$x) } }; if($script:job.State -in 'Completed','Failed','Stopped'){ $timer.Stop(); $final = Receive-Job -Job $script:job -Keep -EA SilentlyContinue; foreach($x in @($final)){ AppendLog ([string]$x) }; Remove-Job -Job $script:job -Force -EA SilentlyContinue; $script:job=$null; AppendLog "\n=== Finished ===\n" } } catch {} } })

# Initialize
# Prefill Welcome fields and Config fields
Get-DefaultsUI
if (-not [string]::IsNullOrWhiteSpace($tbCli.Text)) { $tbWelcomeCli.Text = $tbCli.Text } else { $tbWelcomeCli.Text = (Join-Path (Split-Path -Parent $PSScriptRoot) 'Evaluate-STIG.ps1') }
$tbWelcomeArgs.Text = $tbArgs.Text
try {
  # Detect elevation
  $script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

  # Prepopulate with test values when Dummy-Evaluate.ps1 is present
  $dummy = Join-Path $PSScriptRoot 'Dummy-Evaluate.ps1'
  if (Test-Path -LiteralPath $dummy) {
    # Use Dummy-Evaluate.ps1 as the target script
    $tbWelcomeCli.Text = $dummy
    if ($tbWelcomeArgs.Text -eq $script:PlaceholderArgs -or [string]::IsNullOrWhiteSpace($tbWelcomeArgs.Text)) {
      $tbWelcomeArgs.ForeColor = [System.Drawing.Color]::Black
      $tbWelcomeArgs.Text = '-OutputPath "C:\\Users\\Public\\Documents" -FileNamePrefix HostInfo'
    }
    # Also prefill Configure values for quick testing
    if ([string]::IsNullOrWhiteSpace($tbTask.Text)) { $tbTask.Text = 'HostInfo Test' }
    if ([string]::IsNullOrWhiteSpace($tbDesc.Text)) { $tbDesc.Text = 'Test task to generate HostInfo output using Dummy-Evaluate.ps1' }
    $rbOnce.Checked = $true
    $dtStart.Value = (Get-Date).AddMinutes(1)
    $numDelay.Value = [decimal]0
    $rbUser.Checked = $true
    # Only default to Highest if elevated; otherwise leave unchecked to avoid Access Denied
    $cbHighest.Checked = [bool]$script:IsAdmin
    if ([string]::IsNullOrWhiteSpace($tbRunAs.Text)) { $tbRunAs.Text = "$env:USERDOMAIN\$env:USERNAME" }
    # Ensure internal mirror and selections are in sync
    $tbArgs.Text = $tbWelcomeArgs.Text
  }
} catch {}
try {
  if (-not $script:IsAdmin) {
    # Add visual hint when not elevated
    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = 'Note: Not elevated. SYSTEM and Highest may require Administrator.'
    $hint.Location = New-Object System.Drawing.Point(10, ($gbRunAs.Bottom + 4))
    $hint.AutoSize = $true
    $hint.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#B45309') # amber-700
    $p.Controls.Add($hint)
  }
} catch {}
[void]$form.ShowDialog()
