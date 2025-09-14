#requires -Version 5.1
<#!
EvalauteStigScheduler.GUI.ps1

Purpose: Standalone WinForms GUI wrapper for running a PowerShell script (e.g., EvalauteStigScheduler.ps1)
- Works on PowerShell 5.1
- No compiled code; only built-in WinForms
- Does NOT modify the target script; discovers parameters dynamically and runs it
- Presents a modern-looking UI, runs in a background job, and streams output live

Usage:
- Run: powershell -ExecutionPolicy Bypass -File .\EvalauteStigScheduler.GUI.ps1
- Select your script (defaults to EvalauteStigScheduler.ps1 in same folder if available)
- Fill parameters, click Run. View output live. Cancel/Save log available.

Note: If the original script needs elevation or special context, run this GUI in an elevated PowerShell.
!#>

param(
    [string]$DefaultScript = (Join-Path -Path $PSScriptRoot -ChildPath 'EvalauteStigScheduler.ps1')
)

# Load WinForms
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Global state
$script:CurrentJob = $null
$script:PollTimer = $null
$script:ParamControls = @{}
$script:DiscoveredParams = @()
$script:ScriptPath = $null

function New-Label {
    param(
        [string]$Text,
        [int]$X,
        [int]$Y,
        [int]$W = 300,
        [int]$H = 22,
        [System.Drawing.Font]$Font
    )
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = $Text
    $lbl.Location = New-Object System.Drawing.Point($X, $Y)
    $lbl.Size = New-Object System.Drawing.Size($W, $H)
    if ($Font) { $lbl.Font = $Font }
    return $lbl
}

function New-TextBox {
    param(
        [int]$X,
        [int]$Y,
        [int]$W = 420,
        [int]$H = 26
    )
    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Location = New-Object System.Drawing.Point($X, $Y)
    $tb.Size = New-Object System.Drawing.Size($W, $H)
    $tb.BorderStyle = 'FixedSingle'
    return $tb
}

function New-Button {
    param(
        [string]$Text,
        [int]$X,
        [int]$Y,
        [int]$W = 120,
        [int]$H = 32
    )
    $btn = New-Object System.Windows.Forms.Button
    $btn.Text = $Text
    $btn.Location = New-Object System.Drawing.Point($X, $Y)
    $btn.Size = New-Object System.Drawing.Size($W, $H)
    $btn.FlatStyle = 'System'
    return $btn
}

function New-CheckBox {
    param(
        [string]$Text,
        [int]$X,
        [int]$Y
    )
    $cb = New-Object System.Windows.Forms.CheckBox
    $cb.Text = $Text
    $cb.Location = New-Object System.Drawing.Point($X, $Y)
    return $cb
}

function New-ComboBox {
    param(
        [int]$X,
        [int]$Y,
        [int]$W = 420,
        [int]$H = 26
    )
    $cb = New-Object System.Windows.Forms.ComboBox
    $cb.Location = New-Object System.Drawing.Point($X, $Y)
    $cb.Size = New-Object System.Drawing.Size($W, $H)
    $cb.DropDownStyle = 'DropDownList'
    return $cb
}

function New-Numeric {
    param(
        [int]$X,
        [int]$Y,
        [int]$W = 160,
        [int]$H = 26,
        [int]$Decimals = 0
    )
    $num = New-Object System.Windows.Forms.NumericUpDown
    $num.Location = New-Object System.Drawing.Point($X, $Y)
    $num.Size = New-Object System.Drawing.Size($W, $H)
    $num.Maximum = [decimal]::Parse('1000000000')
    $num.Minimum = [decimal]::Parse('-1000000000')
    $num.DecimalPlaces = $Decimals
    return $num
}

function Show-Error {
    param([string]$Message)
    [System.Windows.Forms.MessageBox]::Show($Message, 'Error', 'OK', 'Error') | Out-Null
}

function Show-Info {
    param([string]$Message)
    [System.Windows.Forms.MessageBox]::Show($Message, 'Info', 'OK', 'Information') | Out-Null
}

function Get-ScriptCommand {
    param([string]$Path)
    try {
        $resolved = (Resolve-Path -Path $Path -ErrorAction Stop).ProviderPath
        $cmd = Get-Command -ErrorAction Stop -CommandType ExternalScript $resolved
        return $cmd
    }
    catch {
        return $null
    }
}

function Discover-Parameters {
    param([string]$Path)

    $cmd = Get-ScriptCommand -Path $Path
    if (-not $cmd) { return @() }

    $params = @()
    foreach ($p in $cmd.Parameters.Values) {
        # Gather ValidateSet if present
        $validateSet = $null
        foreach ($attr in $p.Attributes) {
            if ($attr -and $attr.TypeId -and $attr.TypeId.Name -eq 'ValidateSetAttribute') {
                $validateSet = @($attr.ValidValues)
            }
        }
        $isMandatory = $false
        foreach ($attr in $p.Attributes) {
            if ($attr -and $attr.TypeId -and $attr.TypeId.Name -eq 'ParameterAttribute') {
                if ($attr.Mandatory) { $isMandatory = $true }
            }
        }

        $params += [pscustomobject]@{
            Name         = $p.Name
            Aliases      = @($p.Aliases)
            Type         = $p.ParameterType
            ValidateSet  = $validateSet
            IsMandatory  = [bool]$isMandatory
        }
    }

    # Sort: mandatory first, then name
    $params = $params | Sort-Object -Property @{Expression='IsMandatory';Descending=$true}, Name
    return $params
}

function Build-ParamControls {
    param(
        [System.Windows.Forms.Panel]$Container,
        [System.Collections.IEnumerable]$Params
    )

    $Container.Controls.Clear()
    $script:ParamControls = @{}

    $y = 10
    $leftMargin = 10
    $gap = 6

    foreach ($p in $Params) {
        $displayName = if ($p.IsMandatory) { "* $($p.Name)" } else { $p.Name }
        $lbl = New-Label -Text $displayName -X $leftMargin -Y $y -W 320 -H 22 -Font $boldFont
        $Container.Controls.Add($lbl)
        $y += 22

        $ctrl = $null
        $browseBtn = $null

        # Decide control based on type / validateset / name
        $typeName = $p.Type.FullName
        $isSwitch = $typeName -eq 'System.Management.Automation.SwitchParameter'
        $isBool = $typeName -eq 'System.Boolean'
        $isInt = $typeName -in 'System.Int32','System.Int64'
        $isDouble = $typeName -in 'System.Double','System.Decimal','System.Single'
        $isDateTime = $typeName -eq 'System.DateTime'
        $hasValidateSet = ($p.ValidateSet -and $p.ValidateSet.Count -gt 0)
        $looksLikePath = ($p.Name -match 'Path$' -or $typeName -in 'System.IO.FileInfo','System.IO.DirectoryInfo','System.IO.FileSystemInfo')

        if ($isSwitch) {
            $ctrl = New-CheckBox -Text "Enable" -X $leftMargin -Y $y
        }
        elseif ($hasValidateSet) {
            $ctrl = New-ComboBox -X $leftMargin -Y $y -W 420
            $null = $ctrl.Items.AddRange([object[]]$p.ValidateSet)
            if ($p.IsMandatory -and $ctrl.Items.Count -gt 0) { $ctrl.SelectedIndex = 0 }
        }
        elseif ($isInt) {
            $ctrl = New-Numeric -X $leftMargin -Y $y -W 160 -Decimals 0
        }
        elseif ($isDouble) {
            $ctrl = New-Numeric -X $leftMargin -Y $y -W 200 -Decimals 2
        }
        elseif ($isDateTime) {
            $ctrl = New-Object System.Windows.Forms.DateTimePicker
            $ctrl.Location = New-Object System.Drawing.Point($leftMargin, $y)
            $ctrl.Size = New-Object System.Drawing.Size(220, 26)
            $ctrl.Format = 'Custom'
            $ctrl.CustomFormat = 'yyyy-MM-dd HH:mm:ss'
            $ctrl.ShowUpDown = $true
        }
        else {
            $ctrl = New-TextBox -X $leftMargin -Y $y -W 420
            if ($looksLikePath) {
                $browseBtn = New-Button -Text 'Browse…' -X ($leftMargin + 430) -Y ($y - 1) -W 90 -H 28
                $browseBtn.Add_Click({
                    if ($p.Type.FullName -eq 'System.IO.DirectoryInfo') {
                        $fbd = New-Object System.Windows.Forms.FolderBrowserDialog
                        if ($fbd.ShowDialog() -eq 'OK') { $ctrl.Text = $fbd.SelectedPath }
                    }
                    else {
                        $ofd = New-Object System.Windows.Forms.OpenFileDialog
                        $ofd.CheckFileExists = $false
                        $ofd.Multiselect = $false
                        if ($ofd.ShowDialog() -eq 'OK') { $ctrl.Text = $ofd.FileName }
                    }
                })
            }
        }

        $Container.Controls.Add($ctrl)
        if ($browseBtn) { $Container.Controls.Add($browseBtn) }

        $script:ParamControls[$p.Name] = [pscustomobject]@{ Control = $ctrl; Meta = $p }
        $y += ($ctrl.Height + $gap)
    }
}

function Collect-ParameterValues {
    $values = @{}
    foreach ($entry in $script:ParamControls.GetEnumerator()) {
        $name = $entry.Key
        $ctrl = $entry.Value.Control
        $meta = $entry.Value.Meta
        $typeName = $meta.Type.FullName

        if ($typeName -eq 'System.Management.Automation.SwitchParameter') {
            if ($ctrl.Checked) { $values[$name] = $true }
        }
        elseif ($meta.ValidateSet -and $meta.ValidateSet.Count -gt 0) {
            if ($ctrl.SelectedItem) { $values[$name] = [string]$ctrl.SelectedItem }
        }
        elseif ($typeName -in 'System.Int32','System.Int64') {
            $values[$name] = [int64]$ctrl.Value
        }
        elseif ($typeName -in 'System.Double','System.Decimal','System.Single') {
            $values[$name] = [double]$ctrl.Value
        }
        elseif ($typeName -eq 'System.DateTime') {
            $values[$name] = [datetime]$ctrl.Value
        }
        elseif ($typeName -in 'System.Boolean') {
            $values[$name] = [bool]([string]$ctrl.Text)
        }
        else {
            $text = [string]$ctrl.Text
            if ($text -ne '') { $values[$name] = $text }
        }
    }
    return $values
}

function Apply-ParameterValues {
    param([hashtable]$Values)
    if (-not $Values) { return }
    foreach ($entry in $script:ParamControls.GetEnumerator()) {
        $name = $entry.Key
        if (-not $Values.ContainsKey($name)) { continue }
        $ctrl = $entry.Value.Control
        $meta = $entry.Value.Meta
        $typeName = $meta.Type.FullName
        $val = $Values[$name]

        if ($typeName -eq 'System.Management.Automation.SwitchParameter') {
            $ctrl.Checked = [bool]$val
        }
        elseif ($meta.ValidateSet -and $meta.ValidateSet.Count -gt 0) {
            $idx = $ctrl.Items.IndexOf([string]$val)
            if ($idx -ge 0) { $ctrl.SelectedIndex = $idx }
        }
        elseif ($typeName -in 'System.Int32','System.Int64') {
            $ctrl.Value = [int64]$val
        }
        elseif ($typeName -in 'System.Double','System.Decimal','System.Single') {
            $ctrl.Value = [double]$val
        }
        elseif ($typeName -eq 'System.DateTime') {
            try { $ctrl.Value = [datetime]$val } catch {}
        }
        elseif ($typeName -in 'System.Boolean') {
            $ctrl.Text = ([bool]$val).ToString()
        }
        else {
            $ctrl.Text = [string]$val
        }
    }
}

function Get-PresetRoot {
    $root = Join-Path -Path $env:ProgramData -ChildPath 'StigWizard\\Presets'
    try { if (-not (Test-Path $root)) { $null = New-Item -ItemType Directory -Path $root -Force } } catch {}
    return $root
}

function Get-PresetPathForScript {
    param([string]$ScriptPath)
    if (-not $ScriptPath) { return $null }
    $name = [IO.Path]::GetFileNameWithoutExtension($ScriptPath)
    $root = Get-PresetRoot
    return (Join-Path -Path $root -ChildPath ("{0}.json" -f $name))
}

function Save-CurrentPreset {
    if (-not $script:ScriptPath) { Show-Error 'No script selected.'; return }
    $args = Collect-ParameterValues
    $presetPath = Get-PresetPathForScript -ScriptPath $script:ScriptPath
    try {
        $obj = [pscustomobject]@{
            Script  = $script:ScriptPath
            SavedOn = (Get-Date)
            Values  = $args
        }
        $obj | ConvertTo-Json -Depth 5 | Out-File -FilePath $presetPath -Encoding UTF8 -Force
        Show-Info "Preset saved: $presetPath"
    }
    catch { Show-Error "Failed to save preset: $($_.Exception.Message)" }
}

function Load-PresetForCurrentScript {
    if (-not $script:ScriptPath) { Show-Error 'No script selected.'; return }
    $presetPath = Get-PresetPathForScript -ScriptPath $script:ScriptPath
    if (-not (Test-Path $presetPath)) { Show-Error 'No preset found for this script.'; return }
    try {
        $json = Get-Content -Path $presetPath -Raw -ErrorAction Stop
        $obj = $json | ConvertFrom-Json -ErrorAction Stop
        if ($obj -and $obj.Values) { Apply-ParameterValues -Values $obj.Values }
        else { Show-Error 'Preset file is invalid.' }
    }
    catch { Show-Error "Failed to load preset: $($_.Exception.Message)" }
}

function Ensure-LogFolder {
    $folder = Join-Path -Path $PSScriptRoot -ChildPath 'logs'
    try { if (-not (Test-Path $folder)) { $null = New-Item -ItemType Directory -Path $folder -Force } } catch {}
    return $folder
}

function Append-ColoredText {
    param([string]$Text)
    if (-not $Text) { return }
    $lines = ($Text -split "\r?\n")
    foreach ($line in $lines) {
        if ($line -eq '') { $rtbOutput.AppendText("`r`n"); continue }
        $color = $rtbOutput.ForeColor
        $upper = $line.ToUpperInvariant()
        if ($upper -match 'FATAL|ERROR|EXCEPTION') {
            $color = [System.Drawing.Color]::FromArgb(220,80,80)
        }
        elseif ($upper -match 'WARN|WARNING') {
            $color = [System.Drawing.Color]::FromArgb(220,180,80)
        }
        elseif ($upper -match 'SUCCESS|PASS|OK') {
            $color = [System.Drawing.Color]::FromArgb(80,200,120)
        }
        elseif ($upper -match '^\[[0-9:\\- ]+\]') {
            $color = [System.Drawing.Color]::FromArgb(160,160,160)
        }

        $rtbOutput.SelectionStart = $rtbOutput.TextLength
        $rtbOutput.SelectionLength = 0
        $rtbOutput.SelectionColor = $color
        $rtbOutput.AppendText($line + "`r`n")
        $rtbOutput.SelectionColor = $rtbOutput.ForeColor
    }
}

function Toggle-RunState {
    param(
        [bool]$IsRunning
    )
    $btnRun.Enabled = -not $IsRunning
    $btnCancel.Enabled = $IsRunning
    $btnSave.Enabled = -not $IsRunning
    $btnRefresh.Enabled = -not $IsRunning
    $tbScript.Enabled = -not $IsRunning
    $btnBrowseScript.Enabled = -not $IsRunning
    $btnSavePreset.Enabled = -not $IsRunning
    $btnLoadPreset.Enabled = -not $IsRunning
    if ($IsRunning) {
        $lblStatus.Text = 'Running'
        $progress.Style = 'Marquee'
        $script:RunStart = Get-Date
    }
    else {
        $lblStatus.Text = 'Idle'
        $progress.Style = 'Blocks'
    }
}

function Start-ScriptJob {
    param(
        [string]$Path,
        [hashtable]$Arguments
    )
    if (-not (Test-Path -Path $Path)) {
        Show-Error "Script not found: $Path"
        return
    }

    $rtbOutput.AppendText("`n=== Starting: $Path ===`n")
    if ($Arguments.Count -gt 0) {
        Append-ColoredText "Arguments:"
        foreach ($k in $Arguments.Keys) { Append-ColoredText (" - {0} = {1}" -f $k, $Arguments[$k]) }
    }
    $rtbOutput.AppendText("`n")

    $script:CurrentJob = Start-Job -Name 'ScriptRun' -ScriptBlock {
        param($p, $argsHash)
        try {
            & $p @argsHash 2>&1 | ForEach-Object {
                if ($_ -is [System.Management.Automation.ErrorRecord]) {
                    "ERROR: $($_.ToString())"
                }
                else {
                    $_ | Out-String
                }
            }
        }
        catch {
            "FATAL: $($_.Exception.Message)"
        }
    } -ArgumentList $Path, $Arguments

    if (-not $script:PollTimer) {
        $script:PollTimer = New-Object System.Windows.Forms.Timer
        $script:PollTimer.Interval = 500
        $script:PollTimer.Add_Tick({
            if ($script:CurrentJob) {
                try {
                    $data = Receive-Job -Job $script:CurrentJob -Keep -ErrorAction SilentlyContinue
                    if ($data) {
                        foreach ($d in @($data)) { Append-ColoredText ($d -as [string]) }
                        $rtbOutput.ScrollToCaret()
                    }
                    if ($script:CurrentJob.State -in 'Completed','Failed','Stopped') {
                        $script:PollTimer.Stop()
                        $final = Receive-Job -Job $script:CurrentJob -Keep -ErrorAction SilentlyContinue
                        foreach ($d in @($final)) { Append-ColoredText ($d -as [string]) }
                        Remove-Job -Job $script:CurrentJob -Force -ErrorAction SilentlyContinue
                        $script:CurrentJob = $null
                        Append-ColoredText "=== Finished ==="
                        Toggle-RunState -IsRunning:$false
                    }
                }
                catch {
                    # Ignore transient polling errors
                }
            }
        })
    }
    $script:PollTimer.Start()
}

function Cancel-JobIfAny {
    if ($script:CurrentJob) {
        try { Stop-Job -Job $script:CurrentJob -Force -ErrorAction SilentlyContinue } catch {}
    }
}

# Build UI
[System.Windows.Forms.Application]::EnableVisualStyles()
$font = New-Object System.Drawing.Font('Segoe UI', 9)
$boldFont = New-Object System.Drawing.Font('Segoe UI Semibold', 9)

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Script Runner — Modern GUI (PS 5.1)'
$form.Size = New-Object System.Drawing.Size(1050, 700)
$form.StartPosition = 'CenterScreen'
$form.Font = $font
$form.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#F5F6FA')
$form.KeyPreview = $true

# Header panel
$header = New-Object System.Windows.Forms.Panel
$header.Dock = 'Top'
$header.Height = 60
$header.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#1F2937')
$form.Controls.Add($header)

$lblTitle = New-Label -Text 'PowerShell Script Runner' -X 12 -Y 12 -W 600 -H 24 -Font (New-Object System.Drawing.Font('Segoe UI Semibold', 12))
$lblTitle.ForeColor = [System.Drawing.Color]::White
$header.Controls.Add($lblTitle)

$lblSubtitle = New-Label -Text 'Run any script with dynamic parameters. No code changes required.' -X 12 -Y 32 -W 700 -H 20 -Font (New-Object System.Drawing.Font('Segoe UI', 9))
$lblSubtitle.ForeColor = [System.Drawing.Color]::White
$header.Controls.Add($lblSubtitle)

# Script selector row
$lblScript = New-Label -Text 'Script:' -X 12 -Y 75 -W 80 -H 22 -Font $boldFont
$form.Controls.Add($lblScript)

$tbScript = New-TextBox -X 80 -Y 72 -W 780 -H 26
$form.Controls.Add($tbScript)

$btnBrowseScript = New-Button -Text 'Browse…' -X 870 -Y 70 -W 90 -H 30
$form.Controls.Add($btnBrowseScript)

$btnRefresh = New-Button -Text 'Refresh Params' -X 965 -Y 70 -W 60 -H 30
$btnRefresh.Text = '↻'
$form.Controls.Add($btnRefresh)

# Split container: left = params, right = output
$split = New-Object System.Windows.Forms.SplitContainer
$split.Location = New-Object System.Drawing.Point(10, 110)
$split.Size = New-Object System.Drawing.Size(1015, 500)
$split.SplitterDistance = 520
$split.IsSplitterFixed = $false
$split.BorderStyle = 'None'
$form.Controls.Add($split)

# Left panel (parameters)
$panelParams = New-Object System.Windows.Forms.Panel
$panelParams.Dock = 'Fill'
$panelParams.AutoScroll = $true
$panelParams.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#FFFFFF')
$split.Panel1.Controls.Add($panelParams)

# Right panel (output)
$panelOutput = New-Object System.Windows.Forms.Panel
$panelOutput.Dock = 'Fill'
$panelOutput.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#111827')
$split.Panel2.Controls.Add($panelOutput)

$rtbOutput = New-Object System.Windows.Forms.RichTextBox
$rtbOutput.Dock = 'Fill'
$rtbOutput.BackColor = [System.Drawing.ColorTranslator]::FromHtml('#111827')
$rtbOutput.ForeColor = [System.Drawing.ColorTranslator]::FromHtml('#D1D5DB')
$rtbOutput.Font = New-Object System.Drawing.Font('Consolas', 10)
$rtbOutput.ReadOnly = $true
$rtbOutput.BorderStyle = 'None'
$panelOutput.Controls.Add($rtbOutput)

# Bottom actions
$btnRun = New-Button -Text 'Run' -X 10 -Y 620 -W 120 -H 34
$form.Controls.Add($btnRun)

$btnCancel = New-Button -Text 'Cancel' -X 140 -Y 620 -W 120 -H 34
$btnCancel.Enabled = $false
$form.Controls.Add($btnCancel)

$btnSave = New-Button -Text 'Save Log…' -X 270 -Y 620 -W 120 -H 34
$form.Controls.Add($btnSave)

$lblHint = New-Label -Text '* Mandatory parameters' -X 410 -Y 625 -W 250 -H 22 -Font $font
$form.Controls.Add($lblHint)

# Extra action buttons
$btnCopy = New-Button -Text 'Copy All' -X 640 -Y 620 -W 120 -H 34
$form.Controls.Add($btnCopy)

$btnOpenLogs = New-Button -Text 'Open Log Folder' -X 770 -Y 620 -W 140 -H 34
$form.Controls.Add($btnOpenLogs)

$btnSavePreset = New-Button -Text 'Save Preset' -X 920 -Y 620 -W 120 -H 34
$form.Controls.Add($btnSavePreset)

$btnLoadPreset = New-Button -Text 'Load Preset' -X 920 -Y 585 -W 120 -H 30
$form.Controls.Add($btnLoadPreset)

# Status bar
$statusStrip = New-Object System.Windows.Forms.StatusStrip
$lblStatus = New-Object System.Windows.Forms.ToolStripStatusLabel
$lblStatus.Text = 'Idle'
$lblDuration = New-Object System.Windows.Forms.ToolStripStatusLabel
$lblDuration.Text = '00:00:00'
$toolHost = New-Object System.Windows.Forms.ToolStripControlHost (New-Object System.Windows.Forms.ProgressBar)
$progress = $toolHost.Control
$progress.Width = 150
$progress.Style = 'Blocks'
$statusStrip.Items.Add($lblStatus) | Out-Null
$statusStrip.Items.Add((New-Object System.Windows.Forms.ToolStripStatusLabel ' | ')) | Out-Null
$statusStrip.Items.Add($lblDuration) | Out-Null
$statusStrip.Items.Add((New-Object System.Windows.Forms.ToolStripStatusLabel ' ')) | Out-Null
$statusStrip.Items.Add($toolHost) | Out-Null
$statusStrip.Dock = 'Bottom'
$form.Controls.Add($statusStrip)

# Wire up events
$btnBrowseScript.Add_Click({
    $ofd = New-Object System.Windows.Forms.OpenFileDialog
    $ofd.Filter = 'PowerShell Scripts (*.ps1)|*.ps1|All files (*.*)|*.*'
    $ofd.Multiselect = $false
    if ($tbScript.Text -and (Test-Path $tbScript.Text)) {
        $ofd.InitialDirectory = Split-Path -Path $tbScript.Text -Parent
    }
    if ($ofd.ShowDialog() -eq 'OK') {
        $tbScript.Text = $ofd.FileName
        $script:ScriptPath = $ofd.FileName
        $script:DiscoveredParams = Discover-Parameters -Path $script:ScriptPath
        Build-ParamControls -Container $panelParams -Params $script:DiscoveredParams
    }
})

$btnRefresh.Add_Click({
    if (-not (Test-Path $tbScript.Text)) { Show-Error 'Select a script first.'; return }
    $script:ScriptPath = $tbScript.Text
    $script:DiscoveredParams = Discover-Parameters -Path $script:ScriptPath
    if (-not $script:DiscoveredParams -or $script:DiscoveredParams.Count -eq 0) {
        Show-Error 'No parameters discovered. The script may not define a param() block.'
    }
    Build-ParamControls -Container $panelParams -Params $script:DiscoveredParams
})

$btnRun.Add_Click({
    if (-not (Test-Path $tbScript.Text)) { Show-Error 'Select a script first.'; return }
    $argsHash = Collect-ParameterValues

    # Validate mandatory parameters
    $missing = @()
    foreach ($p in $script:DiscoveredParams) {
        if ($p.IsMandatory -and -not $argsHash.ContainsKey($p.Name)) {
            # Allow switch mandatory: must be explicitly set
            if ($p.Type.FullName -eq 'System.Management.Automation.SwitchParameter') {
                $missing += $p.Name
            }
            elseif ($p.ValidateSet -and $p.ValidateSet.Count -gt 0) {
                # Require a choice
                $missing += $p.Name
            }
            else {
                $missing += $p.Name
            }
        }
    }
    if ($missing.Count -gt 0) { Show-Error ("Missing mandatory parameters: " + ($missing -join ', ')); return }

    Toggle-RunState -IsRunning:$true
    $rtbOutput.Clear()
    Start-ScriptJob -Path $tbScript.Text -Arguments $argsHash
})

$btnCancel.Add_Click({ Cancel-JobIfAny })

$btnSave.Add_Click({
    $sfd = New-Object System.Windows.Forms.SaveFileDialog
    $sfd.Filter = 'Text Files (*.txt)|*.txt|All files (*.*)|*.*'
    $sfd.FileName = 'ScriptOutput_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.txt'
    if ($sfd.ShowDialog() -eq 'OK') {
        try { $rtbOutput.Text | Out-File -FilePath $sfd.FileName -Encoding UTF8 -Force; }
        catch { Show-Error "Failed to save log: $($_.Exception.Message)" }
    }
})

$form.Add_FormClosing({ Cancel-JobIfAny })

# Wire extra actions
$btnCopy.Add_Click({
    try {
        $rtbOutput.SelectAll(); $rtbOutput.Copy();
        $rtbOutput.DeselectAll()
    } catch {}
})

$btnOpenLogs.Add_Click({
    $folder = Ensure-LogFolder
    Start-Process explorer.exe $folder
})

$btnSavePreset.Add_Click({ Save-CurrentPreset })
$btnLoadPreset.Add_Click({ Load-PresetForCurrentScript })

# Keyboard shortcuts
$form.Add_KeyDown({
    param($sender, $e)
    if ($e.KeyCode -eq 'F5') { $btnRun.PerformClick(); $e.Handled = $true }
    elseif ($e.KeyCode -eq 'Escape') { $btnCancel.PerformClick(); $e.Handled = $true }
    elseif ($e.Control -and $e.KeyCode -eq 'S') { $btnSave.PerformClick(); $e.Handled = $true }
    elseif ($e.Control -and $e.KeyCode -eq 'C') { $btnCopy.PerformClick(); $e.Handled = $true }
})

# Default script pre-fill
if ($DefaultScript -and (Test-Path $DefaultScript)) {
    $tbScript.Text = $DefaultScript
    $script:ScriptPath = $DefaultScript
    $script:DiscoveredParams = Discover-Parameters -Path $script:ScriptPath
    if ($script:DiscoveredParams -and $script:DiscoveredParams.Count -gt 0) {
        Build-ParamControls -Container $panelParams -Params $script:DiscoveredParams
    }
}

# Tick to update duration while running
$durationTimer = New-Object System.Windows.Forms.Timer
$durationTimer.Interval = 500
$durationTimer.Add_Tick({
    if ($lblStatus.Text -eq 'Running' -and $script:RunStart) {
        $elapsed = (Get-Date) - $script:RunStart
        $lblDuration.Text = ([TimeSpan]$elapsed).ToString()
    }
})
$durationTimer.Start()

# Show the form
[void]$form.ShowDialog()
