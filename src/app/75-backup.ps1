# =============================================================================
# 13. BACKUP & RESTORE CENTER
# =============================================================================

# Export .vdowns System Profile
if ($btnExportProfile) {
    $btnExportProfile.Add_Click({
        $sfd = New-Object System.Windows.Forms.SaveFileDialog
        $sfd.Filter = "VDOWNS Profile (*.vdowns)|*.vdowns|JSON Files (*.json)|*.json"
        $sfd.FileName = "VDOWNS_Profile_$(Get-Date -Format 'yyyyMMdd').vdowns"
        if ($sfd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            try {
                $profileObj = @{
                    Version         = $script:VdownsVersion
                    Date            = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
                    SelectedApps    = @($script:InstallList | Where-Object { $_.Check.IsChecked } | ForEach-Object { @{ Id = $_.Id; Name = $_.Name } })
                    SelectedTweaks  = @($script:TweakList | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.Name })
                    SelectedDebloat = @($script:DebloatList | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.Name })
                }
                $jsonStr = $profileObj | ConvertTo-Json -Depth 5
                Set-Content -Path $sfd.FileName -Value $jsonStr -Encoding UTF8 -ErrorAction Stop
                Write-AppLog "Profile exported to: $($sfd.FileName)" "SUCCESS"
                [System.Windows.MessageBox]::Show("Profile saved successfully!`nPath: $($sfd.FileName)", "Profile Saved", "OK", "Information")
            } catch {
                Write-AppLog "Failed to export profile: $($_.Exception.Message)" "ERROR"
            }
        }
    })
}

# Import .vdowns System Profile
if ($btnImportProfile) {
    $btnImportProfile.Add_Click({
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Filter = "VDOWNS Profile (*.vdowns)|*.vdowns|JSON Files (*.json)|*.json"
        if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            try {
                $rawJson = Get-Content -LiteralPath $ofd.FileName -Raw -Encoding UTF8 | ConvertFrom-Json
                $props = @($rawJson.PSObject.Properties.Name)
                if (($props -notcontains 'SelectedApps') -and ($props -notcontains 'SelectedTweaks') -and ($props -notcontains 'SelectedDebloat')) {
                    throw "File is not a valid VDOWNS profile (missing SelectedApps/SelectedTweaks/SelectedDebloat)."
                }

                # Reset current selections before applying profile
                foreach ($item in $script:InstallList) { $item.Check.IsChecked = $false }
                foreach ($t in $script:TweakList)      { $t.Check.IsChecked = $false }
                foreach ($d in $script:DebloatList)    { $d.Check.IsChecked = $false }

                # Check matching apps (support both raw ID list and object list)
                $importedApps = @()
                if ($null -ne $rawJson.SelectedApps) {
                    $importedApps = @($rawJson.SelectedApps | Where-Object { $_ } | ForEach-Object { if ($_.Id) { "$($_.Id)" } else { "$_" } })
                }
                $appCount = 0
                foreach ($item in $script:InstallList) {
                    if ($importedApps -contains $item.Id) {
                        $item.Check.IsChecked = $true
                        $appCount++
                    }
                }
                Update-AppSelectionState

                $importedTweaks = if ($null -ne $rawJson.SelectedTweaks) { @($rawJson.SelectedTweaks | Where-Object { $_ }) } else { @() }
                $tweakCount = 0
                foreach ($t in $script:TweakList) {
                    if ($importedTweaks -contains $t.Name) { $t.Check.IsChecked = $true; $tweakCount++ }
                }

                $importedDebloat = if ($null -ne $rawJson.SelectedDebloat) { @($rawJson.SelectedDebloat | Where-Object { $_ }) } else { @() }
                $debloatCount = 0
                foreach ($d in $script:DebloatList) {
                    if ($importedDebloat -contains $d.Name) { $d.Check.IsChecked = $true; $debloatCount++ }
                }

                $missingApps = @($importedApps | Where-Object { $id = $_; ($script:InstallList | Where-Object { $_.Id -eq $id }).Count -eq 0 }).Count
                $missNote = if ($missingApps -gt 0) { "`n($missingApps app ID(s) from the profile were not found in the current catalog.)" } else { "" }
                Write-AppLog "Profile imported from: $($ofd.FileName) ($appCount apps, $tweakCount tweaks, $debloatCount debloat)" "SUCCESS"
                Show-Page "install"
                [System.Windows.MessageBox]::Show("Profile imported successfully!`nApps: $appCount | Tweaks: $tweakCount | Debloat: $debloatCount$missNote`nClick INSTALL SELECTED to begin installation.", "Profile Loaded", "OK", "Information")
            } catch {
                Write-AppLog "Failed to import profile: $($_.Exception.Message)" "ERROR"
                [System.Windows.MessageBox]::Show("Could not import profile:`n$($_.Exception.Message)", "Import Error", "OK", "Error")
            }
        }
    })
}

# Generate Unattended Standalone Setup Script (.ps1)
if ($btnExportUnattendedScript) {
    $btnExportUnattendedScript.Add_Click({
        $sfd = New-Object System.Windows.Forms.SaveFileDialog
        $sfd.Filter = "PowerShell Script (*.ps1)|*.ps1"
        $sfd.FileName = "VDOWNS_Unattended_Setup_$(Get-Date -Format 'yyyyMMdd').ps1"
        if ($sfd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            try {
                $selectedApps = @($script:InstallList | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.Id })
                $selectedTweakItems = @($script:TweakList | Where-Object { $_.Check.IsChecked })
                $selectedDebloatItems = @($script:DebloatList | Where-Object { $_.Check.IsChecked })

                # Single-quoted literals in the generated script: nothing in the data gets expanded there
                $appsLines = ($selectedApps | ForEach-Object { "    '" + ($_ -replace "'", "''") + "'" }) -join "`r`n"
                $debloatPatterns = @($selectedDebloatItems | ForEach-Object { $_.Pat } | ForEach-Object { $_ })
                $debloatLines = ($debloatPatterns | ForEach-Object { "    '" + ($_ -replace "'", "''") + "'" }) -join "`r`n"

                # Embed the exact Do block the GUI runs for every selected tweak (plus parent registry key creation)
                $tweakBlocks = foreach ($t in $selectedTweakItems) {
                    $tn = $t.Name -replace "'", "''"
                    $body = $t.Do.ToString().Trim()
                    $regPaths = @($t.State | Where-Object { $_ -and $_.Reg } | ForEach-Object { $_.Reg } | Sort-Object -Unique)
                    $prepLines = ($regPaths | ForEach-Object {
                        $rp = $_ -replace "'", "''"
                        "        if (-not (Test-Path -LiteralPath '$rp')) { New-Item -Path '$rp' -Force | Out-Null }"
                    }) -join "`r`n"
                    $prepBlock = if ($prepLines) { "$prepLines`r`n" } else { "" }
@"
try {
    Write-Host 'Applying: $tn' -ForegroundColor Cyan
    & {
        `$ErrorActionPreference = 'Stop'
$prepBlock        $body
    }
    `$tweaksApplied++
} catch {
    Write-Host ('Failed: $tn - ' + `$_.Exception.Message) -ForegroundColor Red
}
"@
                }
                $tweaksBlock = if ($tweakBlocks) { ($tweakBlocks -join "`r`n") } else { "Write-Host 'No tweaks selected.' -ForegroundColor DarkGray" }

                $scriptContent = @"
<#
.SYNOPSIS
    VDOWNS PRIME v$($script:VdownsVersion) - Automated Standalone Unattended Deployment Script
    Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
#>
# Self-elevation check
if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")) {
    Start-Process powershell.exe "-NoProfile -ExecutionPolicy Bypass -File `"`$PSCommandPath`"" -Verb RunAs
    Exit
}

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "   VDOWNS PRIME - Standalone Unattended Deployment Engine  " -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

# 1. Restore Point
try {
    Write-Host "`n[1/4] Creating System Restore Point..." -ForegroundColor Yellow
    `$sysDrive = if (`$env:SystemDrive) { "`$(`$env:SystemDrive)\" } else { "C:\" }
    Enable-ComputerRestore -Drive `$sysDrive -ErrorAction Stop
    Checkpoint-Computer -Description "VDOWNS_Automated_Setup" -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop
    Write-Host "Restore point created." -ForegroundColor Green
} catch {
    Write-Host "Restore point skipped: `$(`$_.Exception.Message)" -ForegroundColor DarkGray
}

# 2. Batch Winget Installations
Write-Host "`n[2/4] Installing Applications via Winget..." -ForegroundColor Yellow
`$appsToInstall = @(
$appsLines
)
if (`$appsToInstall.Count -gt 0 -and -not (Get-Command winget -ErrorAction SilentlyContinue)) {
    Write-Host "Winget not found - skipping application installs." -ForegroundColor Red
} else {
    foreach (`$appId in `$appsToInstall) {
        if ([string]::IsNullOrWhiteSpace(`$appId)) { continue }
        Write-Host "Installing `$appId..." -ForegroundColor Cyan
        winget install --id `$appId -e --silent --accept-source-agreements --accept-package-agreements --disable-interactivity
        if (`$LASTEXITCODE -ne 0 -and `$LASTEXITCODE -notin @(-1978335135, -1978335189, 3010, 1641)) {
            Write-Host "  Failed (`$LASTEXITCODE): `$appId" -ForegroundColor Red
        }
    }
}

# 3. System Tweaks Execution
Write-Host "`n[3/4] Applying System Tweaks..." -ForegroundColor Yellow
`$tweaksApplied = 0
$tweaksBlock

# 4. Debloater Execution
Write-Host "`n[4/4] Removing Selected Bloatware Packages..." -ForegroundColor Yellow
`$debloatPatterns = @(
$debloatLines
)
foreach (`$pattern in `$debloatPatterns) {
    `$found = @(Get-AppxPackage -AllUsers -Name `$pattern -EA SilentlyContinue | Where-Object { -not `$_.NonRemovable -and -not `$_.IsFramework })
    foreach (`$pkg in `$found) {
        Write-Host "Removing: `$(`$pkg.Name)" -ForegroundColor Cyan
        try { Remove-AppxPackage -Package `$pkg.PackageFullName -AllUsers -ErrorAction Stop }
        catch { Write-Host "Could not remove `$(`$pkg.Name): `$(`$_.Exception.Message)" -ForegroundColor Red }
    }
}

# Explorer Refresh
if (`$tweaksApplied -gt 0) { Stop-Process -Name explorer -Force -EA SilentlyContinue }
Write-Host "`n==========================================================" -ForegroundColor Green
Write-Host "DEPLOYMENT COMPLETE!" -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Green
"@
                Set-Content -Path $sfd.FileName -Value $scriptContent -Encoding UTF8
                Write-AppLog "Unattended setup script generated: $($sfd.FileName)" "SUCCESS"
                [System.Windows.MessageBox]::Show("Standalone setup script generated successfully!`nPath: $($sfd.FileName)", "Script Generated", "OK", "Information")
            } catch {
                Write-AppLog "Failed to generate script: $($_.Exception.Message)" "ERROR"
            }
        }
    })
}

# Backup AppData Configurations (.zip) (Asynchronous Runspace)
if ($btnBackupConfig) {
    $btnBackupConfig.Add_Click({
        $sfd = New-Object System.Windows.Forms.SaveFileDialog
        $sfd.Filter = "Zip Files (*.zip)|*.zip"
        $sfd.FileName = "VDOWNS_ConfigBackup_$(Get-Date -Format 'yyyyMMdd').zip"
        if ($sfd.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $destZip = $sfd.FileName

        Write-AppLog "Starting AppData Configuration Backup in background..." "ACTION"
        $btnBackupConfig.IsEnabled = $false

        Start-VdTask 'Invoke-VdConfigBackup' @{ DestZip = $destZip; SH = (New-VdTaskContext) } -OnComplete { if ($btnBackupConfig) { $btnBackupConfig.IsEnabled = $true } }
    })
}

# Restore AppData Configurations (.zip) (Asynchronous Runspace)
if ($btnRestoreConfig) {
    $btnRestoreConfig.Add_Click({
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Filter = "Zip Files (*.zip)|*.zip"
        if ($ofd.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $srcZip = $ofd.FileName

        # Show what the archive will overwrite before touching anything
        $knownItems = [ordered]@{
            "VSCode_User"                      = "VS Code settings"
            "Cursor_User"                      = "Cursor settings"
            ".gitconfig"                       = "Git config"
            "Microsoft.PowerShell_profile.ps1" = "Windows PowerShell profile (runs code every time PowerShell starts)"
            "PowerShell7_profile.ps1"          = "PowerShell 7 profile (runs code every time PowerShell starts)"
            "Terminal_settings.json"           = "Windows Terminal settings"
            "NotepadPlusPlus"                  = "Notepad++ settings"
            "SSH_Config"                       = "SSH config"
            "vscode_extensions.txt"            = "VS Code extension list (extensions will be installed from the Marketplace)"
        }
        $zipPeek = $null
        try {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zipPeek = [System.IO.Compression.ZipFile]::OpenRead($srcZip)
            $topNames = @($zipPeek.Entries | ForEach-Object { ($_.FullName -replace '\\', '/').Split('/')[0] } | Sort-Object -Unique)
        } catch {
            Write-AppLog "Cannot read backup archive: $($_.Exception.Message)" "ERROR"
            return
        } finally {
            if ($zipPeek) { $zipPeek.Dispose() }
        }
        $found = @($knownItems.Keys | Where-Object { $topNames -contains $_ } | ForEach-Object { " - " + $knownItems[$_] })
        if ($found.Count -eq 0) {
            [System.Windows.MessageBox]::Show("This file does not look like a VDOWNS configuration backup.", "Restore", "OK", "Warning")
            return
        }
        $confirmMsg = "The following will be overwritten:`n" + ($found -join "`n") + "`n`nOnly restore backups you created yourself: profiles and extensions can run code.`nYour current files are first saved to %LOCALAPPDATA%\VDOWNS\PreRestore_<date>.`n`nContinue?"
        $res = [System.Windows.MessageBox]::Show($confirmMsg, "Confirm Restore", "YesNo", "Warning")
        if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }

        Write-AppLog "Restoring AppData Configuration Backup in background..." "WARN"
        $btnRestoreConfig.IsEnabled = $false

        Start-VdTask 'Invoke-VdConfigRestore' @{ SrcZip = $srcZip; SH = (New-VdTaskContext) } -OnComplete { if ($btnRestoreConfig) { $btnRestoreConfig.IsEnabled = $true } }
    })
}

# Winget Native Export
if ($btnWingetExport) {
    $btnWingetExport.Add_Click({
        if (-not (Test-WingetAvailable)) { return }
        $sfd = New-Object System.Windows.Forms.SaveFileDialog
        $sfd.Filter = "JSON Files (*.json)|*.json"
        $sfd.FileName = "Winget_Installed_$(Get-Date -Format 'yyyyMMdd').json"
        if ($sfd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $btnWingetExport.IsEnabled = $false
            Write-AppLog "Exporting Winget package list..." "ACTION"
            Start-StreamingCommand -FileName "winget" -ArgList @('export', '-o', $sfd.FileName, '--accept-source-agreements', '--disable-interactivity') -OnComplete {
                if ($btnWingetExport) { $btnWingetExport.IsEnabled = $true }
            }
        }
    })
}

# Winget Native Import
if ($btnWingetImport) {
    $btnWingetImport.Add_Click({
        if (-not (Test-WingetAvailable)) { return }
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Filter = "JSON Files (*.json)|*.json"
        if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $confirm = [System.Windows.MessageBox]::Show("Import and install all packages listed in:`n$($ofd.FileName)`n`nOnly import manifests you trust. Continue?", "Confirm Winget Import", "YesNo", "Warning")
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            $btnWingetImport.IsEnabled = $false
            Write-AppLog "Importing Winget package list..." "ACTION"
            Start-StreamingCommand -FileName "winget" -ArgList @('import', '-i', $ofd.FileName, '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity') -OnComplete {
                if ($btnWingetImport) { $btnWingetImport.IsEnabled = $true }
            }
        }
    })
}
