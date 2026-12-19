# =============================================================================
# 13E. ADD CUSTOM APPLICATION DIALOG
# =============================================================================
if ($btnAddCustomApp) {
    $btnAddCustomApp.Add_Click({
        $dlg = New-Object System.Windows.Window
        $dlg.Title = "Add Custom Software to Catalog"
        $dlg.Width = 480
        $dlg.Height = 500
        $dlg.Background = (Get-VdBrush "#0D1117")
        $dlg.Foreground = (Get-VdBrush "#E6EDF3")
        $dlg.WindowStartupLocation = "CenterOwner"
        $dlg.Owner = $window
        $dlg.ResizeMode = "NoResize"

        $mainStack = New-Object System.Windows.Controls.StackPanel
        $mainStack.Margin = [System.Windows.Thickness]::new(20)

        $t = New-Object System.Windows.Controls.TextBlock
        $t.Text = "➕ Add Application to Catalog"
        $t.FontSize = 18
        $t.FontWeight = "Bold"
        $t.Foreground = (Get-VdBrush "#58A6FF")
        $t.Margin = [System.Windows.Thickness]::new(0, 0, 0, 15)
        [void]$mainStack.Children.Add($t)

        $lbl1 = New-Object System.Windows.Controls.TextBlock; $lbl1.Text = "Application Name (e.g. Tailscale)"; $lbl1.FontSize = 12; $lbl1.Foreground = (Get-VdBrush "#8B949E"); $lbl1.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)
        $txtName = New-Object System.Windows.Controls.TextBox; $txtName.Background = (Get-VdBrush "#161B22"); $txtName.Foreground = (Get-VdBrush "#E6EDF3"); $txtName.BorderBrush = (Get-VdBrush "#30363D"); $txtName.Padding = [System.Windows.Thickness]::new(8, 6, 8, 6); $txtName.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
        [void]$mainStack.Children.Add($lbl1); [void]$mainStack.Children.Add($txtName)

        $lbl2 = New-Object System.Windows.Controls.TextBlock; $lbl2.Text = "Winget Package ID (e.g. Tailscale.Tailscale)"; $lbl2.FontSize = 12; $lbl2.Foreground = (Get-VdBrush "#8B949E"); $lbl2.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)
        $txtId = New-Object System.Windows.Controls.TextBox; $txtId.Background = (Get-VdBrush "#161B22"); $txtId.Foreground = (Get-VdBrush "#E6EDF3"); $txtId.BorderBrush = (Get-VdBrush "#30363D"); $txtId.Padding = [System.Windows.Thickness]::new(8, 6, 8, 6); $txtId.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
        [void]$mainStack.Children.Add($lbl2); [void]$mainStack.Children.Add($txtId)

        $lblDesc = New-Object System.Windows.Controls.TextBlock; $lblDesc.Text = "Short Description (Optional)"; $lblDesc.FontSize = 12; $lblDesc.Foreground = (Get-VdBrush "#8B949E"); $lblDesc.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)
        $txtDesc = New-Object System.Windows.Controls.TextBox; $txtDesc.Background = (Get-VdBrush "#161B22"); $txtDesc.Foreground = (Get-VdBrush "#E6EDF3"); $txtDesc.BorderBrush = (Get-VdBrush "#30363D"); $txtDesc.Padding = [System.Windows.Thickness]::new(8, 6, 8, 6); $txtDesc.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
        [void]$mainStack.Children.Add($lblDesc); [void]$mainStack.Children.Add($txtDesc)

        $lbl3 = New-Object System.Windows.Controls.TextBlock; $lbl3.Text = "Category"; $lbl3.FontSize = 12; $lbl3.Foreground = (Get-VdBrush "#8B949E"); $lbl3.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)
        $cbCat = New-Object System.Windows.Controls.ComboBox; $cbCat.Background = (Get-VdBrush "#161B22"); $cbCat.Foreground = (Get-VdBrush "#E6EDF3"); $cbCat.Height = 34; $cbCat.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
        $comboStyle = try { $window.FindResource("DarkComboBox") } catch { $null }
        if ($comboStyle) { $cbCat.Style = $comboStyle }
        $catNames = @($script:CatalogCategories)
        if ($catNames.Count -eq 0) { $catNames = @(($script:DefaultAppsJson | ConvertFrom-Json).PSObject.Properties.Name) }
        foreach ($catName in $catNames) { [void]$cbCat.Items.Add($catName) }
        $cbCat.SelectedIndex = 0
        [void]$mainStack.Children.Add($lbl3); [void]$mainStack.Children.Add($cbCat)

        $lbl4 = New-Object System.Windows.Controls.TextBlock; $lbl4.Text = "Official Web / GitHub URL (Optional)"; $lbl4.FontSize = 12; $lbl4.Foreground = (Get-VdBrush "#8B949E"); $lbl4.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)
        $txtUrl = New-Object System.Windows.Controls.TextBox; $txtUrl.Background = (Get-VdBrush "#161B22"); $txtUrl.Foreground = (Get-VdBrush "#E6EDF3"); $txtUrl.BorderBrush = (Get-VdBrush "#30363D"); $txtUrl.Padding = [System.Windows.Thickness]::new(8, 6, 8, 6); $txtUrl.Margin = [System.Windows.Thickness]::new(0, 0, 0, 15)
        [void]$mainStack.Children.Add($lbl4); [void]$mainStack.Children.Add($txtUrl)

        $btnGrid = New-Object System.Windows.Controls.Grid
        $bc0 = New-Object System.Windows.Controls.ColumnDefinition; $bc0.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
        $bc1 = New-Object System.Windows.Controls.ColumnDefinition; $bc1.Width = [System.Windows.GridLength]::new(10, [System.Windows.GridUnitType]::Pixel)
        $bc2 = New-Object System.Windows.Controls.ColumnDefinition; $bc2.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
        $btnGrid.ColumnDefinitions.Add($bc0); $btnGrid.ColumnDefinitions.Add($bc1); $btnGrid.ColumnDefinitions.Add($bc2)

        $btnSave = New-Object System.Windows.Controls.Button; $btnSave.Content = "SAVE TO CATALOG"; $btnSave.Background = (Get-VdBrush "#238636"); $btnSave.Foreground = [System.Windows.Media.Brushes]::White; $btnSave.FontWeight = "Bold"; $btnSave.Padding = [System.Windows.Thickness]::new(0, 10, 0, 10); $btnSave.Style = $window.Resources["RoundedBtn"]
        $btnCancel = New-Object System.Windows.Controls.Button; $btnCancel.Content = "CANCEL"; $btnCancel.Background = (Get-VdBrush "#21262D"); $btnCancel.Foreground = (Get-VdBrush "#E6EDF3"); $btnCancel.Padding = [System.Windows.Thickness]::new(0, 10, 0, 10); $btnCancel.Style = $window.Resources["RoundedBtn"]

        [System.Windows.Controls.Grid]::SetColumn($btnSave, 0); [void]$btnGrid.Children.Add($btnSave)
        [System.Windows.Controls.Grid]::SetColumn($btnCancel, 2); [void]$btnGrid.Children.Add($btnCancel)
        [void]$mainStack.Children.Add($btnGrid)

        $dlg.Content = $mainStack

        $btnCancel.Add_Click({ $dlg.Close() })

        $btnSave.Add_Click({
            $nameVal = $txtName.Text.Trim()
            $idVal = $txtId.Text.Trim()
            $descVal = $txtDesc.Text.Trim()
            $catVal = $cbCat.SelectedItem
            $urlVal = $txtUrl.Text.Trim()

            if ([string]::IsNullOrWhiteSpace($nameVal) -or [string]::IsNullOrWhiteSpace($idVal)) {
                [System.Windows.MessageBox]::Show("App Name and Winget ID are required.", "Validation Error", "OK", "Warning")
                return
            }

            if (-not (Test-VdWingetPackageId $idVal)) {
                [System.Windows.MessageBox]::Show("Invalid Winget ID. Use Publisher.Package format (e.g. Vendor.App) or a 12-character Store ID.", "Invalid ID", "OK", "Warning")
                return
            }

            if (-not [string]::IsNullOrWhiteSpace($urlVal) -and -not (Test-VdHttpUrl $urlVal)) {
                [System.Windows.MessageBox]::Show("The URL must be a valid http:// or https:// address.", "Invalid URL", "OK", "Warning")
                return
            }

            if ([string]::IsNullOrWhiteSpace($catVal)) {
                [System.Windows.MessageBox]::Show("Please choose a category.", "Validation Error", "OK", "Warning")
                return
            }

            $dup = $script:InstallList | Where-Object { "$($_.Id)".Equals($idVal, [System.StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
            if ($dup) {
                [System.Windows.MessageBox]::Show("Package ID '$idVal' is already in the catalog as '$($dup.Name)' ($($dup.Category)).", "Duplicate Entry", "OK", "Warning")
                return
            }

            try {
                $customDir = Split-Path $script:CustomAppsFile -Parent
                if (-not (Test-Path -LiteralPath $customDir)) { New-Item -ItemType Directory -Path $customDir -Force -ErrorAction Stop | Out-Null }
                $customCatalog = if (Test-Path -LiteralPath $script:CustomAppsFile) {
                    Get-Content -LiteralPath $script:CustomAppsFile -Raw -Encoding UTF8 | ConvertFrom-Json
                } else {
                    [pscustomobject]@{}
                }

                $newObj = [ordered]@{ Name = $nameVal; Id = $idVal; Desc = $(if ($descVal) { $descVal } else { $idVal }) }
                if (-not [string]::IsNullOrWhiteSpace($urlVal)) { $newObj["Url"] = $urlVal }

                if ($customCatalog.PSObject.Properties.Name -contains $catVal) {
                    $customCatalog.$catVal = @($customCatalog.$catVal) + $newObj
                } else {
                    $customCatalog | Add-Member -MemberType NoteProperty -Name $catVal -Value @($newObj)
                }

                # Atomic write via temp file to avoid corrupting custom-apps.json
                $tmpPath = "$($script:CustomAppsFile).tmp"
                $customCatalog | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $tmpPath -Encoding UTF8 -Force -ErrorAction Stop
                Move-Item -LiteralPath $tmpPath -Destination $script:CustomAppsFile -Force -ErrorAction Stop

                Write-AppLog "Custom app '$nameVal' ($idVal) added to $catVal and saved to $($script:CustomAppsFile)." "SUCCESS"
                Initialize-AppCatalog
                $dlg.Close()
                [System.Windows.MessageBox]::Show("Application '$nameVal' added to $catVal and loaded in App Center.", "App Added", "OK", "Information")
            } catch {
                Write-AppLog "Failed to save custom app: $($_.Exception.Message)" "ERROR"
                [System.Windows.MessageBox]::Show("Could not save custom application:`n$($_.Exception.Message)", "Save Failed", "OK", "Error")
            }
        })

        $dlg.ShowDialog() | Out-Null
    })
}
