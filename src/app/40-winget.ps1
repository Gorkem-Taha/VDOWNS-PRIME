# =============================================================================
# 8. WINGET MANAGER MODULE
# =============================================================================
$script:WingetQuerySeq = 0

function Set-WingetBusy([string]$Message) {
    $panel = Get-UIElement "wingetProgressPanel"
    $txt = Get-UIElement "wingetProgressText"
    if ($Message) {
        if ($txt) { $txt.Text = $Message }
        if ($panel) { $panel.Visibility = "Visible" }
    } elseif ($panel) { $panel.Visibility = "Collapsed" }
}

function Show-WingetPackageList {
    param([array]$Items, [ValidateSet('list', 'search')][string]$Kind = 'list')
    if (-not $wingetResultsContainer) { return }
    $wingetResultsContainer.Children.Clear()
    [void]$script:WingetList.Clear()

    $wrapPanel = New-Object System.Windows.Controls.WrapPanel

    foreach ($item in @($Items | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace($_.Id) })) {
        $pkgId = "$($item.Id)".Trim()
        $isTruncated = $pkgId.EndsWith([string][char]0x2026)
        $isLocalOnly = ($Kind -eq 'list') -and ([string]::IsNullOrWhiteSpace($item.Source) -or $pkgId -match '^(ARP|MSIX)\\')

        $card = New-Object System.Windows.Controls.Border
        $card.CornerRadius = [System.Windows.CornerRadius]::new(8)
        $card.Background = $surfaceBrush
        $card.BorderBrush = $borderBrush
        $card.BorderThickness = [System.Windows.Thickness]::new(1)
        $card.Margin = [System.Windows.Thickness]::new(4)
        $card.Padding = [System.Windows.Thickness]::new(12, 10, 12, 10)
        $card.Width = 280
        $card.Cursor = [System.Windows.Input.Cursors]::Hand

        $cbContent = New-Object System.Windows.Controls.StackPanel

        $nameText = New-Object System.Windows.Controls.TextBlock
        $nameText.Text = $item.Name
        $nameText.FontWeight = "SemiBold"
        $nameText.FontSize = 13
        $nameText.TextTrimming = "CharacterEllipsis"

        $idText = New-Object System.Windows.Controls.TextBlock
        $idText.Text = "ID: $pkgId"
        $idText.ToolTip = $pkgId
        $idText.Foreground = $accentBrush
        $idText.FontSize = 11
        $idText.Margin = [System.Windows.Thickness]::new(0, 2, 0, 0)
        $idText.TextTrimming = "CharacterEllipsis"

        $verText = New-Object System.Windows.Controls.TextBlock
        $verText.Text = "Version: $(if ($item.Version) { $item.Version } else { 'N/A' }) | Source: $(if ($item.Source) { $item.Source } else { 'Local' })"
        $verText.Foreground = $textDimBrush
        $verText.FontSize = 10
        $verText.Margin = [System.Windows.Thickness]::new(0, 2, 0, 0)

        [void]$cbContent.Children.Add($nameText)
        [void]$cbContent.Children.Add($idText)
        [void]$cbContent.Children.Add($verText)

        # Quick Action Buttons per card
        $btnGrid = New-Object System.Windows.Controls.Grid
        $btnGrid.Margin = [System.Windows.Thickness]::new(0, 8, 0, 2)
        $cDef1 = New-Object System.Windows.Controls.ColumnDefinition
        $cDef1.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
        $cDefSep = New-Object System.Windows.Controls.ColumnDefinition
        $cDefSep.Width = New-Object System.Windows.GridLength(6, [System.Windows.GridUnitType]::Pixel)
        $cDef2 = New-Object System.Windows.Controls.ColumnDefinition
        $cDef2.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
        [void]$btnGrid.ColumnDefinitions.Add($cDef1)
        [void]$btnGrid.ColumnDefinitions.Add($cDefSep)
        [void]$btnGrid.ColumnDefinitions.Add($cDef2)

        $roundedStyle = try { $window.FindResource("RoundedBtn") } catch { $null }

        $instCardBtn = New-Object System.Windows.Controls.Button
        $instCardBtn.Content = "Install"
        $instCardBtn.Background = $successBrush
        $instCardBtn.Foreground = [System.Windows.Media.Brushes]::White
        $instCardBtn.FontSize = 11
        $instCardBtn.Padding = [System.Windows.Thickness]::new(0, 5, 0, 5)
        $instCardBtn.Cursor = [System.Windows.Input.Cursors]::Hand
        if ($roundedStyle) { $instCardBtn.Style = $roundedStyle }
        if ($isLocalOnly -or $isTruncated) {
            $instCardBtn.IsEnabled = $false
            $instCardBtn.ToolTip = if ($isTruncated) { "Package ID was truncated by winget output; search by name for the full ID." } else { "Local (non-winget) package cannot be installed via winget." }
        }
        [System.Windows.Controls.Grid]::SetColumn($instCardBtn, 0)

        $uninstCardBtn = New-Object System.Windows.Controls.Button
        $uninstCardBtn.Content = "Uninstall"
        $uninstCardBtn.Background = $dangerBrush
        $uninstCardBtn.Foreground = [System.Windows.Media.Brushes]::White
        $uninstCardBtn.FontSize = 11
        $uninstCardBtn.Padding = [System.Windows.Thickness]::new(0, 5, 0, 5)
        $uninstCardBtn.Cursor = [System.Windows.Input.Cursors]::Hand
        if ($roundedStyle) { $uninstCardBtn.Style = $roundedStyle }
        if ($Kind -eq 'search' -or $isTruncated) {
            $uninstCardBtn.IsEnabled = $false
            $uninstCardBtn.ToolTip = if ($isTruncated) { "Package ID was truncated by winget output." } else { "Scan Installed packages to uninstall." }
        }
        [System.Windows.Controls.Grid]::SetColumn($uninstCardBtn, 2)

        [void]$btnGrid.Children.Add($instCardBtn)
        [void]$btnGrid.Children.Add($uninstCardBtn)
        [void]$cbContent.Children.Add($btnGrid)

        $instCardBtn.Tag = @{ Id = $pkgId; Name = "$($item.Name)" }
        $uninstCardBtn.Tag = $instCardBtn.Tag

        $instCardBtn.Add_Click({
            $pkg = $this.Tag
            if (-not (Test-WingetAvailable)) { return }
            if (-not (Test-VdWingetPackageId $pkg.Id)) { Write-AppLog "Refusing unexpected package id: $($pkg.Id)" "ERROR"; return }
            Write-AppLog "Installing package: $($pkg.Name) ($($pkg.Id))..." "ACTION"
            Start-StreamingCommand -FileName "winget" -ArgList @('install', '--id', $pkg.Id, '-e', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
        })

        $uninstCardBtn.Add_Click({
            $pkg = $this.Tag
            if (-not (Test-WingetAvailable)) { return }
            if ([string]::IsNullOrWhiteSpace($pkg.Id) -or $pkg.Id -match '[\x00-\x1F\x7F"]' -or $pkg.Id.StartsWith('-') -or $pkg.Id.EndsWith('\')) {
                Write-AppLog "Refusing unexpected package id: $($pkg.Id)" "ERROR"; return
            }
            $res = [System.Windows.MessageBox]::Show("Uninstall $($pkg.Name)?`n($($pkg.Id))", "Confirm Uninstall", "YesNo", "Warning")
            if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }
            Write-AppLog "Uninstalling package: $($pkg.Name) ($($pkg.Id))..." "WARN"
            Start-StreamingCommand -FileName "winget" -ArgList @('uninstall', '--id', $pkg.Id, '-e', '--silent', '--accept-source-agreements', '--disable-interactivity', '--force')
        })

        $card.Child = $cbContent
        $card.Add_MouseEnter({ $this.Background = $hoverBrush; $this.BorderBrush = $accentBrush })
        $card.Add_MouseLeave({ $this.Background = $surfaceBrush; $this.BorderBrush = $borderBrush })

        [void]$wrapPanel.Children.Add($card)
        [void]$script:WingetList.Add(@{ Id = $pkgId; Name = "$($item.Name)"; Card = $card })
    }
    [void]$wingetResultsContainer.Children.Add($wrapPanel)
}

# Search Installed Filter (culture-invariant so Turkish Windows I/i matches properly) + Enter for online search
if ($wingetSearchBox) {
    $wingetSearchBox.Add_TextChanged({
        $query = $wingetSearchBox.Text.ToLowerInvariant()
        if ($wingetSearchPlaceholder) {
            $wingetSearchPlaceholder.Visibility = if ($query.Length -gt 0) { "Collapsed" } else { "Visible" }
        }
        foreach ($item in $script:WingetList) {
            $visible = ($query.Length -eq 0) -or ($item.Name.ToLowerInvariant().Contains($query)) -or ($item.Id.ToLowerInvariant().Contains($query))
            $item.Card.Visibility = if ($visible) { "Visible" } else { "Collapsed" }
        }
    })
    $wingetSearchBox.Add_KeyDown({
        param($s, $e)
        $null = $s
        if ($e.Key -eq [System.Windows.Input.Key]::Return -and $btnWingetSearch -and $btnWingetSearch.IsEnabled) {
            $q = $wingetSearchBox.Text.Trim()
            if ($q.Length -gt 0) { Start-WingetQuery 'search' $q }
        }
    })
}

# Scan installed packages / search the repository (background task, guarded against concurrent clicks)
function Start-WingetQuery {
    param([ValidateSet('list', 'search')][string]$Kind, [string]$Query)
    if (-not (Test-WingetAvailable)) { return }
    $script:WingetQuerySeq++
    $script:LastWingetQueryKind = $Kind
    if ($btnScanWingetInstalled) { $btnScanWingetInstalled.IsEnabled = $false }
    if ($btnWingetSearch) { $btnWingetSearch.IsEnabled = $false }
    $window.Cursor = [System.Windows.Input.Cursors]::Wait
    if ($Kind -eq 'list') {
        Write-AppLog "Scanning installed packages via Winget..." "ACTION"
        Set-WingetBusy "Scanning installed packages..."
    } else {
        Write-AppLog "Searching online Winget repository for: $Query..." "ACTION"
        Set-WingetBusy "Searching the Winget repository for '$Query'..."
    }
    Start-VdTask 'Invoke-VdWingetQuery' @{ Kind = $Kind; Query = $Query; SH = (New-VdTaskContext) } -OnComplete {
        param($result)
        $results = @($result | Where-Object { $_ })
        $window.Cursor = [System.Windows.Input.Cursors]::Arrow
        if ($btnScanWingetInstalled) { $btnScanWingetInstalled.IsEnabled = $true }
        if ($btnWingetSearch) { $btnWingetSearch.IsEnabled = $true }
        Set-WingetBusy $null
        Show-WingetPackageList -Items $results -Kind $script:LastWingetQueryKind
        if ($script:LastWingetQueryKind -eq 'list') {
            Write-AppLog "Winget Scan complete: $($results.Count) packages found." "SUCCESS"
        } else {
            Write-AppLog "Winget Online Search complete: $($results.Count) matching packages found." "SUCCESS"
        }
    }
}

if ($btnScanWingetInstalled) { $btnScanWingetInstalled.Add_Click({ Start-WingetQuery 'list' }) }

if ($btnWingetSearch) {
    $btnWingetSearch.Add_Click({
        $query = $wingetSearchBox.Text.Trim()
        if ($query.Length -eq 0) {
            [System.Windows.MessageBox]::Show("Please enter a keyword to search online repo.", "Info", "OK", "Information")
            return
        }
        Start-WingetQuery 'search' $query
    })
}

# Upgrade All Installed Winget Packages
if ($btnWingetUpgradeAll) {
    $btnWingetUpgradeAll.Add_Click({
        if (-not (Test-WingetAvailable)) { return }
        $res = [System.Windows.MessageBox]::Show("Upgrade all installed Winget applications to their latest available versions?", "Upgrade All Apps", "YesNo", "Question")
        if ($res -ne "Yes") { return }
        $btnWingetUpgradeAll.IsEnabled = $false
        Write-AppLog "Starting bulk upgrade of all installed packages via Winget..." "ACTION"
        Start-StreamingCommand -FileName "winget" -ArgList @('upgrade', '--all', '--silent', '--include-unknown', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity') -OnComplete {
            if ($btnWingetUpgradeAll) { $btnWingetUpgradeAll.IsEnabled = $true }
        }
    })
}
