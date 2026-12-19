# =============================================================================
# 11. DEBLOATER
# =============================================================================
# Use exact package names or publisher-qualified patterns to avoid matching unrelated third-party MSIX apps.
$bloatItems = [ordered]@{
    "News, Weather & Money"      = @(@("Microsoft.BingNews","Microsoft.BingWeather","Microsoft.BingFinance"), "Removes Bing News, Weather, and Money apps", $true)
    "Microsoft Solitaire"        = @(@("Microsoft.MicrosoftSolitaireCollection"), "Removes the pre-installed Solitaire game", $true)
    "Get Help & Tips"            = @(@("Microsoft.GetHelp","Microsoft.Getstarted"), "Removes Get Help and Tips (Warning: Win11 built-in troubleshooters rely on Get Help)", $false)
    "Feedback Hub"               = @(@("Microsoft.WindowsFeedbackHub"), "Removes the Feedback/Telemetry Hub", $true)
    "Cortana"                    = @(@("Microsoft.549981C3F5F10"), "Removes the standalone Cortana app (Win10 2004+ / Win11)", $true)
    "People App"                 = @(@("Microsoft.People"), "Removes People/Contacts integration", $false)
    "Media Player / Groove"      = @(@("Microsoft.ZuneMusic"), "Removes Media Player (Win11) / legacy Groove Music (Win10)", $false)
    "Movies & TV"                = @(@("Microsoft.ZuneVideo"), "Removes Movies and TV app", $false)
    "Disney+"                    = @(@("Disney.37853FC22B2CE"), "Removes pre-provisioned Disney+ Store app", $false)
    "3D Viewer & Paint 3D"       = @(@("Microsoft.Microsoft3DViewer","Microsoft.MSPaint"), "Removes 3D Viewer and Paint 3D", $false)
    "Office Hub"                 = @(@("Microsoft.MicrosoftOfficeHub"), "Removes My Office promotional app", $false)
    "OneNote"                    = @(@("Microsoft.Office.OneNote"), "Removes UWP OneNote app", $false)
    "Skype"                      = @(@("Microsoft.SkypeApp"), "Removes consumer Skype", $false)
    "Teams (Personal / Chat)"    = @(@("MicrosoftTeams"), "Removes legacy personal Win11 Chat (keeps work/school MSTeams)", $false)
    "Sticky Notes"               = @(@("Microsoft.MicrosoftStickyNotes"), "Removes Sticky Notes widget", $false)
    "Voice Recorder"             = @(@("Microsoft.WindowsSoundRecorder"), "Removes Voice Recorder", $false)
    "Calculator"                 = @(@("Microsoft.WindowsCalculator"), "Removes Calculator (caution!)", $false)
    "Windows Camera"             = @(@("Microsoft.WindowsCamera"), "Removes default Camera app", $false)
    "Alarms & Clock"             = @(@("Microsoft.WindowsAlarms"), "Removes Alarms and Timer app", $false)
    "Windows Maps"               = @(@("Microsoft.WindowsMaps"), "Removes offline Maps", $false)
    "To-Do"                      = @(@("Microsoft.Todos"), "Removes Microsoft To-Do", $false)
    "Mail, Calendar & Outlook"   = @(@("microsoft.windowscommunicationsapps","Microsoft.OutlookForWindows"), "Removes legacy Mail/Calendar and new Outlook for Windows", $false)
    "Xbox Game Bar"              = @(@("Microsoft.XboxGamingOverlay","Microsoft.XboxGameOverlay"), "Removes Win+G Game Bar (disable Game DVR too to avoid ms-gamingoverlay prompts)", $false)
    "Xbox App"                   = @(@("Microsoft.XboxApp","Microsoft.GamingApp"), "Removes legacy Xbox Companion and modern Xbox app", $false)
    "Xbox Identity Provider"     = @(@("Microsoft.XboxIdentityProvider"), "Caution: breaks sign-in for Game Pass, Minecraft, and Store games", $false)
    "Your Phone / Phone Link"    = @(@("Microsoft.YourPhone","Microsoft.PhoneLink"), "Removes Phone Link", $false)
    "Mixed Reality"              = @(@("Microsoft.MixedReality.Portal"), "Removes VR/MR Portal", $false)
    "Quick Assist"               = @(@("MicrosoftCorporationII.QuickAssist"), "Removes remote support tool", $false)
    "Wallet / Pay"               = @(@("Microsoft.Wallet"), "Removes Microsoft Pay/Wallet", $false)
}

foreach ($k in $bloatItems.Keys) {
    $data = $bloatItems[$k]
    $patterns = $data[0]; $desc = $data[1]; $defaultChecked = $data[2]

    $card = New-Object System.Windows.Controls.Border
    $card.CornerRadius = [System.Windows.CornerRadius]::new(8)
    $card.Background = $surfaceBrush
    $card.BorderBrush = $borderBrush
    $card.BorderThickness = [System.Windows.Thickness]::new(1)
    $card.Padding = [System.Windows.Thickness]::new(12, 10, 12, 10)
    $card.Margin = [System.Windows.Thickness]::new(4)
    $card.Width = 280
    $card.Cursor = [System.Windows.Input.Cursors]::Hand

    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.IsChecked = $defaultChecked
    $cb.Foreground = $textBrush
    $cb.FontSize = 13
    $cb.VerticalContentAlignment = "Top"

    $cbContent = New-Object System.Windows.Controls.StackPanel
    $nameText = New-Object System.Windows.Controls.TextBlock
    $nameText.Text = $k
    $nameText.FontWeight = "SemiBold"
    $descText = New-Object System.Windows.Controls.TextBlock
    $descText.Text = $desc
    $descText.Foreground = $textDimBrush
    $descText.FontSize = 11
    $descText.TextWrapping = "Wrap"
    $descText.Margin = [System.Windows.Thickness]::new(0, 3, 0, 0)
    [void]$cbContent.Children.Add($nameText)
    [void]$cbContent.Children.Add($descText)
    $cb.Content = $cbContent
    $card.Child = $cb

    $card.Add_MouseEnter({ $this.Background = $hoverBrush })
    $card.Add_MouseLeave({ $this.Background = $surfaceBrush })

    [void]$debloatContainer.Children.Add($card)
    [void]$script:DebloatList.Add(@{Check=$cb; Pat=$patterns; Name=$k; Recommended=[bool]$defaultChecked})
}

if ($btnDebloatSelectAll) { $btnDebloatSelectAll.Add_Click({ foreach ($i in $script:DebloatList) { $i.Check.IsChecked = $i.Recommended } }) }
if ($btnDebloatClear) { $btnDebloatClear.Add_Click({ foreach ($i in $script:DebloatList) { $i.Check.IsChecked = $false } }) }

if ($btnRemoveBloat) { $btnRemoveBloat.Add_Click({
    $selected = @($script:DebloatList | Where-Object { $_.Check.IsChecked -eq $true })
    if ($selected.Count -eq 0) {
        [System.Windows.MessageBox]::Show("No items selected.", "Info", "OK", "Information"); return
    }
    $result = [System.Windows.MessageBox]::Show(
        "Selected apps ($($selected.Count)) will be PERMANENTLY removed from your user profile.`nSome system apps cannot be easily restored without PowerShell or Microsoft Store.`n`nAre you sure?",
        "Confirm Debloat", "YesNo", "Warning")
    if ($result -ne [System.Windows.MessageBoxResult]::Yes) { return }

    Write-AppLog "Starting Debloat Process asynchronously..." "ACTION"
    $window.Cursor = [System.Windows.Input.Cursors]::Wait
    if ($btnRemoveBloat) { $btnRemoveBloat.IsEnabled = $false }

    $debloatData = @()
    foreach ($item in $selected) {
        $debloatData += @{ Name = $item.Name; Patterns = $item.Pat }
    }
    $chkProv = Get-UIElement "chkDebloatProvisioned"
    $alsoProvisioned = [bool]($chkProv -and $chkProv.IsChecked)

    Start-VdTask 'Invoke-VdDebloat' @{ Items = $debloatData; Provisioned = $alsoProvisioned; SH = (New-VdTaskContext) } -OnComplete {
        param($result)
        $totalRemoved = @($result) | Select-Object -Last 1
        $window.Cursor = [System.Windows.Input.Cursors]::Arrow
        if ($btnRemoveBloat) { $btnRemoveBloat.IsEnabled = $true }
        if ($null -eq $totalRemoved) {
            Write-AppLog "Debloat task did not return a count (check errors above)." "ERROR"
            return
        }
        Write-AppLog "Debloat sequence completed ($totalRemoved packages removed)!" "SUCCESS"
        [System.Windows.MessageBox]::Show("Cleanup operation complete! Total removed: $totalRemoved packages.", "Done", "OK", "Information")
    }
}) }
