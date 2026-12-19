# =============================================================================
# 7. APP CENTER
# =============================================================================
$script:CustomAppsFile = Join-Path $env:LOCALAPPDATA "VDOWNS\custom-apps.json"
$script:ActiveCategory = "All"
$script:WingetBatchBusy = $false

function Update-AppSelectionState {
    $count = @($script:InstallList | Where-Object { $_.Check.IsChecked -eq $true }).Count
    $suffix = if ($count -gt 0) { " ($count)" } else { "" }
    if ($btnInstall) { $btnInstall.Content = "Install Selected$suffix" }
    if ($btnUninstall) { $btnUninstall.Content = "Uninstall Selected$suffix" }
}

function Update-AppFilter {
    $query = if ($searchBox) { $searchBox.Text.Trim().ToLowerInvariant() } else { "" }
    $catVisible = @{}
    foreach ($item in $script:InstallList) {
        $inCategory = ($script:ActiveCategory -eq "All") -or ($item.Category -eq $script:ActiveCategory)
        $descStr = if ($item.Desc) { "$($item.Desc)".ToLowerInvariant() } else { "" }
        $hit = ($query.Length -eq 0) -or $item.Name.ToLowerInvariant().Contains($query) -or "$($item.Id)".ToLowerInvariant().Contains($query) -or $descStr.Contains($query)
        $vis = if ($inCategory -and $hit) { "Visible" } else { "Collapsed" }
        $item.Card.Visibility = $vis
        if ($vis -eq "Visible") { $catVisible[$item.Category] = $true }
    }
    if ($script:CategorySections) {
        foreach ($name in $script:CategorySections.Keys) {
            $sec = $script:CategorySections[$name]
            $vis = if ($catVisible.ContainsKey($name)) { "Visible" } else { "Collapsed" }
            $sec.Header.Visibility = $vis
            $sec.Panel.Visibility = $vis
        }
    }
}

function Initialize-AppCatalog {
    if ($appContainer) { $appContainer.Children.Clear() }
    $script:InstallList.Clear()
    $chipPanel = Get-UIElement "filterChipsPanel"
    if ($chipPanel) { $chipPanel.Children.Clear() }

    try {
        $jsonPath = Join-Path $ScriptPath "apps.json"
        if (-not (Test-Path -LiteralPath $jsonPath)) {
            $parentDir = Split-Path $ScriptPath -Parent
            if ($parentDir) { $jsonPath = Join-Path $parentDir "apps.json" }
        }
        $jsonContent = $null
        $diskCorrupt = $false
        if (Test-Path -LiteralPath $jsonPath) {
            try {
                $jsonContent = Get-Content -LiteralPath $jsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
            } catch {
                $diskCorrupt = $true
                $bakPath = "$jsonPath.corrupt.$(Get-Date -Format 'yyyyMMdd_HHmmss').bak"
                try {
                    Copy-Item -LiteralPath $jsonPath -Destination $bakPath -Force -ErrorAction Stop
                    Write-AppLog "apps.json on disk is corrupted; preserved backup at $bakPath and loaded built-in catalog." "WARN"
                } catch {
                    Write-AppLog "apps.json on disk is corrupted (backup failed: $($_.Exception.Message)); loaded built-in catalog without overwriting disk file." "WARN"
                }
            }
        }
        if (-not $jsonContent) {
            $jsonContent = $script:DefaultAppsJson | ConvertFrom-Json
            if (-not $diskCorrupt) {
                Write-AppLog "apps.json not found on disk. Initializing embedded catalog..." "INFO"
                try {
                    $targetSave = Join-Path $ScriptPath "apps.json"
                    Set-Content -LiteralPath $targetSave -Value $script:DefaultAppsJson -Encoding UTF8 -Force -ErrorAction Stop
                    Write-AppLog "Restored default apps.json to: $targetSave" "SUCCESS"
                } catch { Write-AppLog "Could not write apps.json (using the built-in catalog): $($_.Exception.Message)" "WARN" }
            }
        }

        # Merge user custom apps stored outside the app folder so upgrades never wipe them
        if (Test-Path -LiteralPath $script:CustomAppsFile) {
            try {
                $customJson = Get-Content -LiteralPath $script:CustomAppsFile -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($cCat in $customJson.PSObject.Properties.Name) {
                    $entries = @($customJson.$cCat)
                    if ($jsonContent.PSObject.Properties.Name -contains $cCat) {
                        $existingIds = @($jsonContent.$cCat | ForEach-Object { "$($_.Id)".ToLowerInvariant() })
                        $toAdd = @($entries | Where-Object { $existingIds -notcontains "$($_.Id)".ToLowerInvariant() })
                        if ($toAdd.Count -gt 0) { $jsonContent.$cCat = @($jsonContent.$cCat) + $toAdd }
                    } else {
                        $jsonContent | Add-Member -MemberType NoteProperty -Name $cCat -Value $entries
                    }
                }
            } catch {
                Write-AppLog "Could not load custom apps from $($script:CustomAppsFile): $($_.Exception.Message)" "WARN"
            }
        }

        if ($jsonContent) {
            $script:CatalogCategories = @($jsonContent.PSObject.Properties.Name)
            $script:CategorySections = [ordered]@{}

            foreach ($categoryName in $jsonContent.PSObject.Properties.Name) {
                $catHeader = New-Object System.Windows.Controls.TextBlock
                $catHeader.Text = $categoryName
                $catHeader.FontSize = 16
                $catHeader.FontWeight = "Bold"
                $catHeader.Foreground = $accentBrush
                $catHeader.Margin = [System.Windows.Thickness]::new(5, 20, 0, 8)
                [void]$appContainer.Children.Add($catHeader)

                $wrapPanel = New-Object System.Windows.Controls.WrapPanel
                $apps = @($jsonContent.$categoryName)

                foreach ($app in $apps) {
                    $appId = "$($app.Id)".Trim()
                    if (-not (Test-VdWingetPackageId $appId)) {
                        Write-AppLog "Skipped catalog entry '$($app.Name)' with invalid Winget ID '$appId'." "WARN"
                        continue
                    }

                    $card = New-Object System.Windows.Controls.Border
                    $card.CornerRadius = [System.Windows.CornerRadius]::new(8)
                    $card.Background = $surfaceBrush
                    $card.BorderBrush = $borderBrush
                    $card.BorderThickness = [System.Windows.Thickness]::new(1)
                    $card.Margin = [System.Windows.Thickness]::new(4)
                    $card.Padding = [System.Windows.Thickness]::new(12, 10, 12, 10)
                    $card.Width = 220
                    $card.Cursor = [System.Windows.Input.Cursors]::Hand

                    $cb = New-Object System.Windows.Controls.CheckBox
                    $cb.Foreground = $textBrush
                    $cb.FontSize = 13
                    $cb.VerticalContentAlignment = "Top"

                    $cbContent = New-Object System.Windows.Controls.StackPanel
                    $nameText = New-Object System.Windows.Controls.TextBlock
                    $nameText.Text = $app.Name
                    $nameText.FontWeight = "SemiBold"
                    $nameText.FontSize = 13

                    $descVal = if ($app.Desc) { "$($app.Desc)" } else { $appId }
                    $descText = New-Object System.Windows.Controls.TextBlock
                    $descText.Text = $descVal
                    $descText.ToolTip = "$($app.Name) ($appId)`n$descVal"
                    $descText.Foreground = $textDimBrush
                    $descText.FontSize = 11
                    $descText.Margin = [System.Windows.Thickness]::new(0, 2, 0, 0)
                    $descText.TextTrimming = "CharacterEllipsis"

                    [void]$cbContent.Children.Add($nameText)
                    [void]$cbContent.Children.Add($descText)

                    if ($app.Url) {
                        $urlBtn = New-Object System.Windows.Controls.Button
                        $urlBtn.Content = "🌐 Web / GitHub"
                        $urlBtn.Foreground = $accentBrush
                        $urlBtn.Background = [System.Windows.Media.Brushes]::Transparent
                        $urlBtn.BorderThickness = [System.Windows.Thickness]::new(0)
                        $urlBtn.FontSize = 10
                        $urlBtn.Cursor = [System.Windows.Input.Cursors]::Hand
                        $urlBtn.HorizontalAlignment = "Left"
                        $urlBtn.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
                        $urlBtn.Tag = "$($app.Url)"
                        $urlBtn.Add_Click({
                            $u = "$($this.Tag)"
                            if (Test-VdHttpUrl $u) { try { Start-Process -FilePath $u } catch { Write-AppLog "Could not open $u : $($_.Exception.Message)" "WARN" } }
                            else { Write-AppLog "Blocked non-web link: $u" "WARN" }
                        })
                        [void]$cbContent.Children.Add($urlBtn)
                    }

                    $cb.Content = $cbContent
                    $card.Child = $cb

                    $card.Add_MouseEnter({ $this.Background = $hoverBrush })
                    $card.Add_MouseLeave({ $this.Background = $surfaceBrush })

                    $cb.Add_Checked({ $this.Parent.BorderBrush = $accentBrush; Update-AppSelectionState })
                    $cb.Add_Unchecked({ $this.Parent.BorderBrush = $borderBrush; Update-AppSelectionState })

                    $appSource = if ($app.PSObject.Properties.Name -contains 'Source' -and $app.Source) { "$($app.Source)" } else { "" }
                    [void]$wrapPanel.Children.Add($card)
                    [void]$script:InstallList.Add(@{
                        Check = $cb; Id = $appId; Name = "$($app.Name)"; Desc = $descVal; Source = $appSource
                        Card = $card; WrapPanel = $wrapPanel; Category = $categoryName
                    })
                }
                [void]$appContainer.Children.Add($wrapPanel)
                $script:CategorySections[$categoryName] = @{ Header = $catHeader; Panel = $wrapPanel }
            }
        } else {
            Write-AppLog "apps.json not found at: $jsonPath" "ERROR"
        }
    } catch {
        Write-AppLog "Failed to load apps.json: $($_.Exception.Message)" "ERROR"
    }

    # Dynamic catalog counts in tab header, placeholder and filter chips
    $totalApps = $script:InstallList.Count
    if ($btnTabCurated) { $btnTabCurated.Content = "📦 Curated Catalog ($totalApps Apps)" }
    if ($searchPlaceholder) { $searchPlaceholder.Text = "  🔍  Search $totalApps software packages by name, keyword, or Winget ID..." }

    if ($chipPanel -and $script:CategorySections) {
        $chipStyle = try { $window.FindResource("SubTabBtn") } catch { $null }
        foreach ($chipName in @("All") + @($script:CategorySections.Keys)) {
            $chip = New-Object System.Windows.Controls.Button
            $chip.Content = if ($chipName -eq "All") { "All ($totalApps)" } else { "$chipName ($(@($script:InstallList | Where-Object { $_.Category -eq $chipName }).Count))" }
            if ($chipStyle) { $chip.Style = $chipStyle }
            $chip.Uid = $chipName
            if ($chipName -eq $script:ActiveCategory) { $chip.Tag = "Active" }
            $chip.Add_Click({
                $script:ActiveCategory = $this.Uid
                foreach ($c in (Get-UIElement "filterChipsPanel").Children) { $c.Tag = if ($c.Uid -eq $script:ActiveCategory) { "Active" } else { $null } }
                Update-AppFilter
            })
            [void]$chipPanel.Children.Add($chip)
        }
    }
    Update-AppFilter
    Update-AppSelectionState
}

Initialize-AppCatalog

# Select All / Deselect All for App Center
if ($btnAppSelectAll) { $btnAppSelectAll.Add_Click({ foreach ($item in $script:InstallList) { if ($item.Card.Visibility -ne "Collapsed") { $item.Check.IsChecked = $true } }; Update-AppSelectionState }) }
if ($btnAppDeselectAll) { $btnAppDeselectAll.Add_Click({ foreach ($item in $script:InstallList) { $item.Check.IsChecked = $false }; Update-AppSelectionState }) }

if ($searchBox) {
    $searchBox.Add_TextChanged({
        if ($searchPlaceholder) {
            $searchPlaceholder.Visibility = if ($searchBox.Text.Length -gt 0) { "Collapsed" } else { "Visible" }
        }
        Update-AppFilter
    })
}

# INSTALL / UNINSTALL selected catalog apps (background task)
function Start-AppBatch {
    param([ValidateSet('install', 'uninstall')][string]$Action)
    if ($script:WingetBatchBusy) {
        [System.Windows.MessageBox]::Show("Another Winget operation is already running. Wait for it to finish.", "Busy", "OK", "Information")
        return
    }
    if (-not (Test-WingetAvailable)) { return }
    $selected = @($script:InstallList | Where-Object { $_.Check.IsChecked -eq $true -and -not [string]::IsNullOrWhiteSpace($_.Id) })
    if ($selected.Count -eq 0) {
        [System.Windows.MessageBox]::Show("No applications selected.", "Info", "OK", "Information")
        return
    }
    if ($Action -eq 'uninstall') {
        $preview = @($selected | Select-Object -First 12 | ForEach-Object { " - $($_.Name) ($($_.Id))" })
        $more = if ($selected.Count -gt 12) { "`n ... and $($selected.Count - 12) more" } else { "" }
        $hiddenCount = @($selected | Where-Object { $_.Card.Visibility -eq "Collapsed" }).Count
        $hiddenNote = if ($hiddenCount -gt 0) { "`n(Includes $hiddenCount app(s) currently hidden by category/search filter.)" } else { "" }
        $msg = "The following $($selected.Count) app(s) will be REMOVED:`n$($preview -join "`n")$more$hiddenNote`n`nContinue?"
        $result = [System.Windows.MessageBox]::Show($msg, "Confirm Uninstall", "YesNo", "Warning")
        if ($result -ne [System.Windows.MessageBoxResult]::Yes) { return }
    }

    $script:WingetBatchBusy = $true
    if ($btnInstall) { $btnInstall.IsEnabled = $false }
    if ($btnUninstall) { $btnUninstall.IsEnabled = $false }
    $panel = Get-UIElement "progressPanel"; if ($panel) { $panel.Visibility = "Visible" }
    $bar = Get-UIElement "progressBar"; if ($bar) { $bar.Value = 0 }

    $apps = @(foreach ($s in $selected) { @{ Id = $s.Id; Name = $s.Name; Source = $s.Source } })
    $ctx = New-VdTaskContext -ProgressBar $bar -ProgressText (Get-UIElement "progressText")
    Start-VdTask 'Invoke-VdWingetBatch' @{ Apps = $apps; Action = $Action; SH = $ctx } -OnComplete {
        $script:WingetBatchBusy = $false
        if ($btnInstall) { $btnInstall.IsEnabled = $true }
        if ($btnUninstall) { $btnUninstall.IsEnabled = $true }
    }
    Write-AppLog "$(if ($Action -eq 'install') { 'Installation' } else { 'Uninstallation' }) started for $($apps.Count) apps..." "ACTION"
}

if ($btnInstall)   { $btnInstall.Add_Click({ Start-AppBatch 'install' }) }
if ($btnUninstall) { $btnUninstall.Add_Click({ Start-AppBatch 'uninstall' }) }
