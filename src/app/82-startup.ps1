# =============================================================================
# 13D. STARTUP PROGRAMS OPTIMIZER
# =============================================================================
$script:StartupItemsList = [System.Collections.ArrayList]::new()
$script:StartupStoreUserV2 = "HKCU:\Software\VDOWNS\DisabledStartupV2"
$script:StartupStoreMachineV2 = "HKLM:\Software\VDOWNS\DisabledStartupV2"
$script:StartupStoreLegacy = "HKCU:\Software\VDOWNS\DisabledStartup"
$script:StartupRunSources = @(
    @{ Label = "HKCU";        Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run";             Approved = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";   Store = $script:StartupStoreUserV2 },
    @{ Label = "HKLM";        Path = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Run";             Approved = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";   Store = $script:StartupStoreMachineV2 },
    @{ Label = "HKLM 32-bit"; Path = "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run"; Approved = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32"; Store = $script:StartupStoreMachineV2 }
)
$script:StartupAllowedPaths = @($script:StartupRunSources | ForEach-Object { $_.Path })

function Open-VdRegistryKey {
    param([string]$Path, [bool]$Writable = $false, [bool]$Create = $false)
    if ($Path -match '^(HKCU|HKLM):\\(.+)$') {
        $hive = if ($Matches[1] -eq 'HKCU') { [Microsoft.Win32.Registry]::CurrentUser } else { [Microsoft.Win32.Registry]::LocalMachine }
        $sub = $Matches[2]
        if ($Create) { return $hive.CreateSubKey($sub) }
        return $hive.OpenSubKey($sub, $Writable)
    }
    throw "Unsupported registry path: $Path"
}

function Set-VdRegistryValue {
    param([string]$Path, [string]$Name, $Value, [string]$Kind = 'String')
    $regKind = [Microsoft.Win32.RegistryValueKind]::String
    try { $regKind = [Microsoft.Win32.RegistryValueKind]$Kind } catch { $regKind = [Microsoft.Win32.RegistryValueKind]::String }
    if ($regKind -eq [Microsoft.Win32.RegistryValueKind]::None -or $regKind -eq [Microsoft.Win32.RegistryValueKind]::Unknown) {
        $regKind = [Microsoft.Win32.RegistryValueKind]::String
    }
    $k = Open-VdRegistryKey -Path $Path -Writable $true -Create $true
    try { $k.SetValue($Name, $Value, $regKind) } finally { if ($k) { $k.Dispose() } }
}

function Remove-VdRegistryValue {
    param([string]$Path, [string]$Name)
    $k = Open-VdRegistryKey -Path $Path -Writable $true
    if (-not $k) { return }
    try { $k.DeleteValue($Name, $true) } finally { $k.Dispose() }
}

function Test-VdStartupApprovedDisabled {
    param([string]$ApprovedPath, [string]$EntryName)
    if ([string]::IsNullOrWhiteSpace($ApprovedPath) -or [string]::IsNullOrWhiteSpace($EntryName)) { return $false }
    try {
        $k = Open-VdRegistryKey -Path $ApprovedPath -Writable $false
        if (-not $k) { return $false }
        try {
            $bytes = $k.GetValue($EntryName, $null)
            if ($bytes -is [byte[]] -and $bytes.Length -ge 1) {
                return (($bytes[0] -band 1) -eq 1)
            }
        } finally { $k.Dispose() }
    } catch { Write-Verbose "StartupApproved read skipped: $($_.Exception.Message)" }
    return $false
}

function Update-StartupList {
    if (-not $startupContainer) { return }
    $startupContainer.Children.Clear()
    $script:StartupItemsList.Clear()
    Write-AppLog "Scanning Windows startup entries..." "INFO"

    $entries = [System.Collections.ArrayList]::new()

    # Active entries: read via Win32 Registry API to preserve raw data, kind and avoid wildcard issues
    foreach ($src in $script:StartupRunSources) {
        try {
            $key = Open-VdRegistryKey -Path $src.Path -Writable $false
            if (-not $key) { continue }
            try {
                foreach ($n in $key.GetValueNames()) {
                    if ([string]::IsNullOrEmpty($n)) { continue }
                    try {
                        $raw = $key.GetValue($n, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                        $kind = $key.GetValueKind($n).ToString()
                        $tmDisabled = Test-VdStartupApprovedDisabled -ApprovedPath $src.Approved -EntryName $n
                        $isCritical = ($n -match '^(SecurityHealth|WindowsDefender|MSASCui)' -or "$raw" -match 'SecurityHealthSystray\.exe|Windows Defender')
                        [void]$entries.Add(@{
                            Name = $n; Raw = $raw; Kind = $kind; RegPath = $src.Path; Source = $src.Label
                            Disabled = $false; TaskMgrDisabled = $tmDisabled; Critical = $isCritical
                            StoreRoot = $src.Store; StoreKey = $null; Legacy = $false
                        })
                    } catch { Write-AppLog "Skipped unreadable startup entry '$n': $($_.Exception.Message)" "WARN" }
                }
            } finally { $key.Dispose() }
        } catch { Write-AppLog "Could not read startup source $($src.Path): $($_.Exception.Message)" "WARN" }
    }

    # Disabled entries (v3.4.0+): separate HKCU and HKLM stores; validate SourcePath against allow-list
    foreach ($storePath in @($script:StartupStoreUserV2, $script:StartupStoreMachineV2)) {
        if (-not (Test-Path -LiteralPath $storePath)) { continue }
        foreach ($sub in @(Get-ChildItem -LiteralPath $storePath -ErrorAction SilentlyContinue)) {
            try {
                $entryName = $sub.GetValue("EntryName")
                $srcPath = $sub.GetValue("SourcePath")
                if ([string]::IsNullOrEmpty($entryName) -or [string]::IsNullOrEmpty($srcPath)) { continue }
                if ($script:StartupAllowedPaths -notcontains $srcPath) {
                    Write-AppLog "Ignored disabled startup entry '$entryName' with disallowed origin '$srcPath'." "WARN"
                    continue
                }
                if ($sub.GetValueNames() -notcontains "Data") { continue }
                $raw = $sub.GetValue("Data", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                $kind = $sub.GetValueKind("Data").ToString()
                $label = ($script:StartupRunSources | Where-Object { $_.Path -eq $srcPath } | Select-Object -First 1).Label
                [void]$entries.Add(@{
                    Name = $entryName; Raw = $raw; Kind = $kind; RegPath = $srcPath
                    Source = $(if ($label) { $label } else { $srcPath }); Disabled = $true
                    TaskMgrDisabled = $false; Critical = $false
                    StoreRoot = $storePath; StoreKey = $sub.PSPath; Legacy = $false
                })
            } catch { Write-AppLog "Skipped corrupted startup backup entry '$($sub.PSChildName)': $($_.Exception.Message)" "WARN" }
        }
    }

    # Disabled entries written by v3.3.x and earlier (flat values, origin unknown -> HKCU Run)
    if (Test-Path -LiteralPath $script:StartupStoreLegacy) {
        try {
            $lkey = Open-VdRegistryKey -Path $script:StartupStoreLegacy -Writable $false
            if ($lkey) {
                try {
                    foreach ($n in $lkey.GetValueNames()) {
                        if ([string]::IsNullOrEmpty($n)) { continue }
                        $raw = $lkey.GetValue($n, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                        $kind = $lkey.GetValueKind($n).ToString()
                        [void]$entries.Add(@{
                            Name = $n; Raw = $raw; Kind = $kind; RegPath = $script:StartupStoreLegacy
                            Source = "HKCU (legacy)"; Disabled = $true; TaskMgrDisabled = $false; Critical = $false
                            StoreRoot = $script:StartupStoreUserV2; StoreKey = $null; Legacy = $true
                        })
                    }
                } finally { $lkey.Dispose() }
            }
        } catch { Write-AppLog "Could not read legacy startup store: $($_.Exception.Message)" "WARN" }
    }

    foreach ($entry in $entries) {
        $prop = $entry.Name
        $val = "$($entry.Raw)"
        $card = New-Object System.Windows.Controls.Border
        $card.Background = (Get-VdBrush "#161B22")
        $card.BorderBrush = (Get-VdBrush "#21262D")
        $card.BorderThickness = [System.Windows.Thickness]::new(1)
        $card.CornerRadius = [System.Windows.CornerRadius]::new(6)
        $card.Padding = [System.Windows.Thickness]::new(10, 8, 10, 8)
        $card.Margin = [System.Windows.Thickness]::new(0, 3, 0, 3)

        $grid = New-Object System.Windows.Controls.Grid
        $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
        $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = [System.Windows.GridLength]::Auto
        $grid.ColumnDefinitions.Add($c0); $grid.ColumnDefinitions.Add($c1); $grid.ColumnDefinitions.Add($c2)

        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.VerticalAlignment = "Center"
        $cb.Margin = [System.Windows.Thickness]::new(0, 0, 10, 0)
        [System.Windows.Controls.Grid]::SetColumn($cb, 0)
        [void]$grid.Children.Add($cb)

        $infoStack = New-Object System.Windows.Controls.StackPanel
        $lblN = New-Object System.Windows.Controls.TextBlock
        $warnTag = if ($entry.Critical) { "  [SECURITY / SYSTEM]" } else { "" }
        $lblN.Text = "$prop  ($($entry.Source))$warnTag"
        $lblN.FontWeight = "Bold"
        $lblN.Foreground = if ($entry.Critical) { Get-VdBrush "#D29922" } else { Get-VdBrush "#E6EDF3" }
        $lblN.FontSize = 12.5

        $lblC = New-Object System.Windows.Controls.TextBlock
        $lblC.Text = $val
        $lblC.ToolTip = "$($entry.RegPath)\$prop`n$val"
        $lblC.Foreground = (Get-VdBrush "#8B949E")
        $lblC.FontSize = 10.5
        $lblC.TextTrimming = "CharacterEllipsis"

        [void]$infoStack.Children.Add($lblN)
        [void]$infoStack.Children.Add($lblC)
        [System.Windows.Controls.Grid]::SetColumn($infoStack, 1)
        [void]$grid.Children.Add($infoStack)

        $statusBorder = New-Object System.Windows.Controls.Border
        $statusBorder.CornerRadius = [System.Windows.CornerRadius]::new(4)
        $statusBorder.Padding = [System.Windows.Thickness]::new(6, 2, 6, 2)
        $statusBorder.VerticalAlignment = "Center"
        $statusText = New-Object System.Windows.Controls.TextBlock
        $statusText.FontSize = 10
        $statusText.FontWeight = "Bold"

        if ($entry.Disabled) {
            $statusBorder.Background = (Get-VdBrush "#3D1F24")
            $statusText.Text = "DISABLED"
            $statusText.Foreground = (Get-VdBrush "#F85149")
        } elseif ($entry.TaskMgrDisabled) {
            $statusBorder.Background = (Get-VdBrush "#3B2E14")
            $statusText.Text = "DISABLED (TASK MGR)"
            $statusText.Foreground = (Get-VdBrush "#D29922")
        } else {
            $statusBorder.Background = (Get-VdBrush "#1F3D2A")
            $statusText.Text = "ENABLED"
            $statusText.Foreground = (Get-VdBrush "#3FB950")
        }
        $statusBorder.Child = $statusText
        [System.Windows.Controls.Grid]::SetColumn($statusBorder, 2)
        [void]$grid.Children.Add($statusBorder)

        $card.Child = $grid
        [void]$startupContainer.Children.Add($card)
        [void]$script:StartupItemsList.Add(@{
            Check = $cb; Name = $prop; Raw = $entry.Raw; Kind = $entry.Kind; RegPath = $entry.RegPath
            Disabled = $entry.Disabled; Critical = $entry.Critical; StoreRoot = $entry.StoreRoot
            StoreKey = $entry.StoreKey; Legacy = $entry.Legacy
        })
    }
    Write-AppLog "Found $($script:StartupItemsList.Count) startup programs." "SUCCESS"
}

if ($btnScanStartup) { $btnScanStartup.Add_Click({ Update-StartupList }) }

if ($btnDisableStartup) {
    $btnDisableStartup.Add_Click({
        $targets = @($script:StartupItemsList | Where-Object { $_.Check.IsChecked -and -not $_.Disabled })
        if ($targets.Count -eq 0) { [System.Windows.MessageBox]::Show("No enabled startup items selected.", "Info", "OK", "Information"); return }
        $critNames = @($targets | Where-Object { $_.Critical } | ForEach-Object { $_.Name })
        $critWarn = if ($critNames.Count -gt 0) { "`n`nWARNING: Selection includes Windows security/system items: $($critNames -join ', ')." } else { "" }
        $res = [System.Windows.MessageBox]::Show("Disable $($targets.Count) startup item(s)?`n`nOriginals and types are preserved in the VDOWNS DisabledStartupV2 store (HKCU for user entries, HKLM for machine entries) and can be re-enabled at any time.$critWarn", "Disable Startup Items", "YesNo", $(if ($critNames.Count -gt 0) { "Warning" } else { "Question" }))
        if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }

        $count = 0
        foreach ($item in $targets) {
            if ($script:StartupAllowedPaths -notcontains $item.RegPath) {
                Write-AppLog "Refused to disable '$($item.Name)': disallowed source '$($item.RegPath)'." "ERROR"
                continue
            }
            $storeRoot = if ($item.StoreRoot) { $item.StoreRoot } else { $script:StartupStoreUserV2 }
            $dst = Join-Path $storeRoot ([guid]::NewGuid().ToString("N"))
            try {
                New-Item -Path $dst -Force -ErrorAction Stop | Out-Null
                Set-VdRegistryValue -Path $dst -Name "EntryName" -Value $item.Name -Kind "String"
                Set-VdRegistryValue -Path $dst -Name "SourcePath" -Value $item.RegPath -Kind "String"
                Set-VdRegistryValue -Path $dst -Name "Data" -Value $item.Raw -Kind $item.Kind
                # Only remove the original once the backup copy is safely written (wildcard-safe Win32 DeleteValue)
                Remove-VdRegistryValue -Path $item.RegPath -Name $item.Name
                $count++
            } catch {
                Remove-Item -LiteralPath $dst -Recurse -Force -ErrorAction SilentlyContinue
                Write-AppLog "Could not disable '$($item.Name)': $($_.Exception.Message)" "ERROR"
            }
        }
        $lvl = if ($count -gt 0) { "SUCCESS" } else { "WARN" }
        Write-AppLog "Disabled $count of $($targets.Count) startup program(s); originals preserved in the VDOWNS store." $lvl
        Update-StartupList
    })
}

if ($btnEnableStartup) {
    $btnEnableStartup.Add_Click({
        $hkcuRun = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
        $targets = @($script:StartupItemsList | Where-Object { $_.Check.IsChecked -and $_.Disabled })
        if ($targets.Count -eq 0) { [System.Windows.MessageBox]::Show("No disabled startup items selected.", "Info", "OK", "Information"); return }
        $count = 0
        foreach ($item in $targets) {
            try {
                # Legacy entries never recorded their origin; HKCU Run is the safest place for them
                $dest = if ($item.Legacy) { $hkcuRun } else { $item.RegPath }
                if ($script:StartupAllowedPaths -notcontains $dest) {
                    Write-AppLog "Blocked re-enable of '$($item.Name)': disallowed destination '$dest'." "ERROR"
                    continue
                }
                $destKey = Open-VdRegistryKey -Path $dest -Writable $true -Create $true
                try {
                    if ($destKey.GetValueNames() -contains $item.Name) {
                        Write-AppLog "Skipped '$($item.Name)': an active entry with the same name already exists." "WARN"
                        continue
                    }
                } finally { if ($destKey) { $destKey.Dispose() } }

                Set-VdRegistryValue -Path $dest -Name $item.Name -Value $item.Raw -Kind $item.Kind
                if ($item.Legacy) {
                    Remove-VdRegistryValue -Path $script:StartupStoreLegacy -Name $item.Name
                } else {
                    Remove-Item -LiteralPath $item.StoreKey -Recurse -Force -ErrorAction SilentlyContinue
                }
                $count++
            } catch {
                Write-AppLog "Could not re-enable '$($item.Name)': $($_.Exception.Message)" "ERROR"
            }
        }
        $lvl = if ($count -gt 0) { "SUCCESS" } else { "WARN" }
        Write-AppLog "Re-enabled $count of $($targets.Count) startup program(s) at their original location." $lvl
        Update-StartupList
    })
}
