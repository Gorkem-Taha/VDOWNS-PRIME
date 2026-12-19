# =============================================================================
# 10. FEATURES & CONFIGURATION
# =============================================================================
$script:IsWindowsHomeEdition = $false
try {
    $edId = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -Name "EditionID" -ErrorAction SilentlyContinue).EditionID
    if ($edId -match 'Core') { $script:IsWindowsHomeEdition = $true }
} catch { Write-Verbose "Edition check skipped." }

function Add-FeatureCard {
    param([string]$Name, [string]$WinName, [string]$Description, [bool]$RequiresPro = $false)

    $card = New-Object System.Windows.Controls.Border
    $card.CornerRadius = [System.Windows.CornerRadius]::new(8)
    $card.Background = $surfaceBrush
    $card.BorderBrush = $borderBrush
    $card.BorderThickness = [System.Windows.Thickness]::new(1)
    $card.Padding = [System.Windows.Thickness]::new(18, 14, 18, 14)
    $card.Margin = [System.Windows.Thickness]::new(0, 5, 0, 5)

    $dockPanel = New-Object System.Windows.Controls.DockPanel

    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.VerticalAlignment = "Center"
    $cb.Margin = [System.Windows.Thickness]::new(0, 0, 15, 0)
    $unsupported = $RequiresPro -and $script:IsWindowsHomeEdition
    if ($unsupported) {
        $cb.IsEnabled = $false
        $cb.ToolTip = "Requires Windows Pro, Enterprise, or Education edition."
    }
    [System.Windows.Controls.DockPanel]::SetDock($cb, "Right")

    $info = New-Object System.Windows.Controls.StackPanel
    $nameText = New-Object System.Windows.Controls.TextBlock
    $nameText.Text = if ($unsupported) { "$Name (Unavailable on Home edition)" } else { $Name }
    $nameText.FontSize = 15
    $nameText.FontWeight = "SemiBold"
    $nameText.Foreground = if ($unsupported) { $textDimBrush } else { $textBrush }
    $descText = New-Object System.Windows.Controls.TextBlock
    $descText.Text = $Description
    $descText.FontSize = 12
    $descText.Foreground = $textDimBrush
    $descText.Margin = [System.Windows.Thickness]::new(0, 3, 0, 0)
    [void]$info.Children.Add($nameText)
    [void]$info.Children.Add($descText)

    [void]$dockPanel.Children.Add($cb)
    [void]$dockPanel.Children.Add($info)
    $card.Child = $dockPanel

    if ($featureContainer) { [void]$featureContainer.Children.Add($card) }
    [void]$script:FeatureList.Add(@{ Check = $cb; WinName = $WinName; Name = $Name })
}

$targetConfigBox = $featureContainer

$featHeader = New-Object System.Windows.Controls.TextBlock
$featHeader.Text = "Windows Optional Features"
$featHeader.FontSize = 18
$featHeader.FontWeight = "SemiBold"
$featHeader.Foreground = $accentBrush
$featHeader.Margin = [System.Windows.Thickness]::new(0, 5, 0, 15)
if ($targetConfigBox) { [void]$targetConfigBox.Children.Add($featHeader) }

Add-FeatureCard -Name "Hyper-V Platform" -WinName "Microsoft-Hyper-V-All" -Description "Hardware virtualization for VMs and Docker (Pro/Enterprise/Education; requires BIOS virtualization)" -RequiresPro $true
Add-FeatureCard -Name "WSL 2 (Linux)" -WinName "Microsoft-Windows-Subsystem-Linux,VirtualMachinePlatform" -Description "Windows Subsystem for Linux + Virtual Machine Platform (run 'wsl --update' after reboot)"
Add-FeatureCard -Name "Windows Sandbox" -WinName "Containers-DisposableClientVM" -Description "Isolated desktop environment for safe testing (Pro/Enterprise/Education)" -RequiresPro $true
Add-FeatureCard -Name ".NET Framework 3.5" -WinName "NetFx3" -Description "Required by legacy applications and games (requires Windows Update access)"

# Maintenance header
$maintHeader = New-Object System.Windows.Controls.TextBlock
$maintHeader.Text = "System Maintenance"
$maintHeader.FontSize = 18
$maintHeader.FontWeight = "SemiBold"
$maintHeader.Foreground = $dangerBrush
$maintHeader.Margin = [System.Windows.Thickness]::new(0, 25, 0, 10)
if ($targetConfigBox) { [void]$targetConfigBox.Children.Add($maintHeader) }

$maintDesc = New-Object System.Windows.Controls.TextBlock
$maintDesc.Text = "Deep System Clean runs Disk Cleanup for a safe allow-list of temp, cache, log, dump and superseded update categories (never touches Downloads, Recycle Bin, previous Windows installations or ESD recovery files)."
$maintDesc.Foreground = $textDimBrush
$maintDesc.FontSize = 13
$maintDesc.TextWrapping = "Wrap"
$maintDesc.Margin = [System.Windows.Thickness]::new(0, 0, 0, 5)
if ($targetConfigBox) { [void]$targetConfigBox.Children.Add($maintDesc) }

if ($btnInstallFeatures) { $btnInstallFeatures.Add_Click({
    # DISM can take minutes: run it in a separate process and stream the output instead of freezing the UI
    $names = @($script:FeatureList | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.WinName -split ',' } | Where-Object { $_ -match '^[A-Za-z0-9\-\.]+$' })
    if ($names.Count -eq 0) { [System.Windows.MessageBox]::Show("No features selected.", "Info", "OK", "Information"); return }
    $list = ($names | ForEach-Object { "'$_'" }) -join ', '
    $featureScript = @"
`$edition = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name EditionID -ErrorAction SilentlyContinue).EditionID
`$restart = `$false
`$failed = 0
foreach (`$f in @($list)) {
    if (`$edition -match 'Core' -and `$f -in @('Microsoft-Hyper-V-All', 'Containers-DisposableClientVM')) {
        Write-Output "  SKIPPED: `$f is not available on Windows `$edition (Home)."
        `$failed++
        continue
    }
    Write-Output "Enabling `$f ..."
    try {
        `$r = Enable-WindowsOptionalFeature -Online -FeatureName `$f -All -NoRestart -ErrorAction Stop
        if (`$r.RestartNeeded) { `$restart = `$true }
        Write-Output "  OK: `$f"
    } catch {
        `$failed++
        Write-Output "  FAILED: `$f - `$(`$_.Exception.Message)"
    }
}
if (`$restart) { Write-Output 'A RESTART is required to finish enabling the selected features.' }
if (`$failed -gt 0) { exit 1 }
if (`$restart) { exit 3010 }
exit 0
"@
    $btnInstallFeatures.IsEnabled = $false
    Write-AppLog "Enabling $($names.Count) Windows feature(s) in the background..." "ACTION"
    Start-PSStreamingCommand -PSScript $featureScript -OnComplete {
        param($result)
        if ($btnInstallFeatures) { $btnInstallFeatures.IsEnabled = $true }
        $code = @($result) | Select-Object -Last 1
        if ($code -eq 3010) {
            [System.Windows.MessageBox]::Show("Selected Windows features were enabled. A system restart is required to finish setup.", "Restart Required", "OK", "Information") | Out-Null
        } elseif ($code -ne 0) {
            [System.Windows.MessageBox]::Show("One or more Windows features failed to enable. Check the Activity Console for details.", "Feature Installation", "OK", "Warning") | Out-Null
        }
    }
}) }

if ($btnDeepClean) { $btnDeepClean.Add_Click({
    $result = [System.Windows.MessageBox]::Show("This will run Disk Cleanup in the background for a safe set of categories:`ntemporary files, caches, logs, crash dumps, Delivery Optimization files and superseded Windows Update files.`n`nNot touched: Downloads, Recycle Bin, previous Windows installations (rollback), Windows ESD files (Reset this PC) and language packs.`nNote: after Update Cleanup, already installed updates can no longer be uninstalled.`n`nContinue?", "Confirm Deep Clean", "YesNo", "Warning")
    if ($result -ne "Yes") { return }
    $btnDeepClean.IsEnabled = $false
    Write-AppLog "Starting Deep System Clean..." "ACTION"
    try {
        $regPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches"
        # Allow-list only: user data (Downloads, Recycle Bin) and recovery data (previous
        # installations, ESD files used by "Reset this PC", language packs) are never selected.
        # Use dedicated slot 0777 so admin/scheduled StateFlags0001 slots are never overwritten.
        $safeHandlers = @(
            "Active Setup Temp Folders", "BranchCache", "D3D Shader Cache", "Delivery Optimization Files",
            "Diagnostic Data Viewer database files", "Downloaded Program Files", "Feedback Hub Archive log files",
            "Internet Cache Files", "Old ChkDsk Files", "RetailDemo Offline Content", "Setup Log Files",
            "System error memory dump files", "System error minidump files", "Temporary Files",
            "Temporary Setup Files", "Thumbnail Cache", "Update Cleanup", "Upgrade Discarded Files",
            "Windows Error Reporting Files", "Windows Upgrade Log Files"
        )
        $enabled = 0
        Get-ChildItem $regPath | ForEach-Object {
            if ($safeHandlers -contains $_.PSChildName) {
                New-ItemProperty -Path $_.PSPath -Name "StateFlags0777" -Value 2 -PropertyType DWORD -Force | Out-Null
                $enabled++
            } else {
                Remove-ItemProperty -Path $_.PSPath -Name "StateFlags0777" -Force -ErrorAction SilentlyContinue
            }
        }
        Write-AppLog "Disk Cleanup categories selected: $enabled (safe allow-list, slot 777)." "INFO"
        Start-StreamingCommand -FileName "cleanmgr.exe" -ArgList @('/sagerun:777') -OnComplete {
            if ($btnDeepClean) { $btnDeepClean.IsEnabled = $true }
            Write-AppLog "Deep System Clean completed." "SUCCESS"
        }
    } catch {
        if ($btnDeepClean) { $btnDeepClean.IsEnabled = $true }
        Write-AppLog "Clean Error: $($_.Exception.Message)" "ERROR"
    }
}) }
