Add-TweakGroup -Title "Essential Privacy" -Tweaks $essentialTweaks -Color "#F85149"
Add-TweakGroup -Title "Interface Explorer" -Tweaks $uiTweaks -Color "#58A6FF"
Add-TweakGroup -Title "Performance Power" -Tweaks $perfTweaks -Color "#3FB950"

function Update-TweakSnapshotBadge {
    $snapNames = @()
    if (Test-Path -LiteralPath "HKCU:\Software\VDOWNS\TweakState") {
        try { $snapNames = @((Get-Item -LiteralPath "HKCU:\Software\VDOWNS\TweakState").GetValueNames()) } catch { $snapNames = @() }
    }
    foreach ($t in $script:TweakList) {
        if ($t.Check) {
            $t.Check.Content = if ($snapNames -contains $t.Name) { "$($t.Name)  [Snapshot saved]" } else { $t.Name }
        }
    }
}

# Apply / revert the selected tweaks (background task; see Invoke-VdTweakBatch)
function Start-TweakBatch {
    param([ValidateSet('Apply', 'Revert')][string]$Mode)
    $selected = @($script:TweakList | Where-Object { $_.Check.IsChecked })
    if ($selected.Count -eq 0) {
        [System.Windows.MessageBox]::Show("No tweaks selected$(if ($Mode -eq 'Revert') { ' to revert' }).", "Info", "OK", "Information")
        return
    }
    $needsExp = @($selected | Where-Object { $_.NeedsExplorerRestart }).Count -gt 0
    $expNote = if ($needsExp) { "`nWindows Explorer will briefly restart to apply UI changes." } else { "" }
    $verbTitle = if ($Mode -eq 'Apply') { 'Apply Tweaks' } else { 'Revert Tweaks' }
    $confirm = [System.Windows.MessageBox]::Show(
        "$(if ($Mode -eq 'Apply') { 'Apply' } else { 'Revert' }) $($selected.Count) selected tweak(s)?$expNote",
        $verbTitle, "YesNo", "Question")
    if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }

    Write-AppLog "$(if ($Mode -eq 'Apply') { 'Applying' } else { 'Reverting' }) $($selected.Count) selected tweaks asynchronously..." $(if ($Mode -eq 'Apply') { 'ACTION' } else { 'WARN' })
    $window.Cursor = [System.Windows.Input.Cursors]::Wait
    $btnApplyTweaks.IsEnabled = $false
    $btnRevertTweaks.IsEnabled = $false
    if ($btnPrimeBoost) { $btnPrimeBoost.IsEnabled = $false }

    $script:LastTweakBatchTotal = $selected.Count
    $script:LastTweakBatchMode = $Mode
    $tweakData = @(foreach ($t in $selected) {
        @{
            Name                 = $t.Name
            ScriptStr            = $(if ($Mode -eq 'Apply') { $t.Do.ToString() } else { $t.Undo.ToString() })
            State                = $t.State
            NeedsExplorerRestart = [bool]$t.NeedsExplorerRestart
        }
    })
    Start-VdTask 'Invoke-VdTweakBatch' @{ Tweaks = $tweakData; Mode = $Mode; SH = (New-VdTaskContext) } -OnComplete {
        param($result)
        $count = @($result) | Select-Object -Last 1
        if ($null -eq $count) { $count = 0 }
        $total = $script:LastTweakBatchTotal
        $mode = $script:LastTweakBatchMode
        Complete-TweakBatch
        $lvl = if ($count -eq $total -and $total -gt 0) { 'SUCCESS' } elseif ($count -gt 0) { 'WARN' } else { 'ERROR' }
        $verb = if ($mode -eq 'Apply') { 'applied' } else { 'reverted' }
        Write-AppLog "Tweak batch finished ($count/$total $verb)." $lvl
    }
}

function Complete-TweakBatch {
    $window.Cursor = [System.Windows.Input.Cursors]::Arrow
    $btnApplyTweaks.IsEnabled = $true
    $btnRevertTweaks.IsEnabled = $true
    if ($btnPrimeBoost) { $btnPrimeBoost.IsEnabled = $true }
    Update-TweakSnapshotBadge
    Update-HealthScoreUI
}

$btnApplyTweaks.Add_Click({ Start-TweakBatch 'Apply' })
$btnRevertTweaks.Add_Click({ Start-TweakBatch 'Revert' })
