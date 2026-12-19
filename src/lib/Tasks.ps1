# Background task library. Loaded (together with VdNative.ps1 and TweakState.ps1) into every
# runspace started by Start-VdTask, and dot-sourced directly by the Pester tests.
#
# $SH is a synchronized hashtable from New-VdTaskContext: Window (for its Dispatcher), LogBox and
# optionally ProgressBar/ProgressText. Every UI update is marshalled to the UI thread here, so the
# task functions themselves never touch WPF objects. All UI helpers are no-ops without a window.

function Test-VdDispatcherOpen($SH) {
    if (-not ($SH -and $SH.Window -and $SH.Window.Dispatcher)) { return $false }
    $disp = $SH.Window.Dispatcher
    if ($disp.PSObject.Properties['HasShutdownStarted'] -and $disp.HasShutdownStarted) { return $false }
    if ($disp.PSObject.Properties['HasShutdownFinished'] -and $disp.HasShutdownFinished) { return $false }
    return $true
}

# Each helper calls Dispatcher.Invoke itself, with the [action] literal next to the values it
# uses (the same pattern as the original handlers). UI errors never abort a background task.
function Write-VdTaskLog {
    param($SH, [string]$Text, [string]$Type = 'INFO')
    if (-not (Test-VdDispatcherOpen $SH) -or -not $SH.LogBox) { return }
    $line = "[$(Get-Date -Format 'HH:mm:ss')] [$Type] $Text`r`n"
    try { $SH.Window.Dispatcher.Invoke([action]{ $SH.LogBox.AppendText($line); $SH.LogBox.ScrollToEnd() }) }
    catch { Write-Verbose "Log line dropped: $($_.Exception.Message)" }
}

function Write-VdTaskRaw {
    param($SH, [string]$Text)
    if (-not (Test-VdDispatcherOpen $SH) -or -not $SH.LogBox) { return }
    $line = "$Text`r`n"
    try { $SH.Window.Dispatcher.Invoke([action]{ $SH.LogBox.AppendText($line); $SH.LogBox.ScrollToEnd() }) }
    catch { Write-Verbose "Output line dropped: $($_.Exception.Message)" }
}

function Set-VdTaskProgress {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Text', Justification = 'Used inside the Dispatcher [action] block')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Percent', Justification = 'Used inside the Dispatcher [action] block')]
    param($SH, [string]$Text, [int]$Percent)
    if (-not (Test-VdDispatcherOpen $SH)) { return }
    try {
        $SH.Window.Dispatcher.Invoke([action]{
            if ($SH.ProgressText) { $SH.ProgressText.Text = $Text }
            if ($SH.ProgressBar) { $SH.ProgressBar.Value = $Percent }
        })
    } catch { Write-Verbose "Progress update dropped: $($_.Exception.Message)" }
}

function Show-VdTaskMessage {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Text', Justification = 'Used inside the Dispatcher [action] block')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Title', Justification = 'Used inside the Dispatcher [action] block')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Buttons', Justification = 'Used inside the Dispatcher [action] block')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Icon', Justification = 'Used inside the Dispatcher [action] block')]
    param($SH, [string]$Text, [string]$Title, [string]$Buttons = 'OK', [string]$Icon = 'Information')
    if (-not (Test-VdDispatcherOpen $SH)) { return }
    try { $SH.Window.Dispatcher.Invoke([action]{ [void][System.Windows.MessageBox]::Show($Text, $Title, $Buttons, $Icon) }) }
    catch { Write-Verbose "Message box skipped: $($_.Exception.Message)" }
}

# ---- winget -------------------------------------------------------------------------------

$script:VdWingetUpdateNotApplicable = -1978335189   # 0x8A15002B APPINSTALLER_CLI_ERROR_UPDATE_NOT_APPLICABLE
$script:VdWingetAlreadyInstalled    = -1978335135   # 0x8A150061 APPINSTALLER_CLI_ERROR_PACKAGE_ALREADY_INSTALLED
$script:VdWingetNoAppsFound         = -1978335212   # 0x8A150014 APPINSTALLER_CLI_ERROR_NO_APPLICATIONS_FOUND
$script:VdWingetRebootRequired      = -1978334967   # 0x8A150109 APPINSTALLER_CLI_ERROR_INSTALL_REBOOT_REQUIRED_TO_FINISH

function Get-VdWingetExitStatus([int]$Code, [string]$Action) {
    if ($Code -eq 0) { return 'Success' }
    if ($Code -in @(3010, 1641, $script:VdWingetRebootRequired)) { return 'RebootRequired' }
    if ($Action -eq 'install' -and $Code -in @($script:VdWingetAlreadyInstalled, $script:VdWingetUpdateNotApplicable)) { return 'AlreadyInstalled' }
    if ($Action -eq 'uninstall' -and $Code -eq $script:VdWingetNoAppsFound) { return 'NotInstalled' }
    return 'Failed'
}

function Get-VdErrorSnippet([string]$Output, [string]$ErrText) {
    $combined = @()
    if (-not [string]::IsNullOrWhiteSpace($ErrText)) { $combined += ($ErrText -split "`r?`n") }
    if (-not [string]::IsNullOrWhiteSpace($Output)) { $combined += ($Output -split "`r?`n") }
    $clean = @($combined | ForEach-Object { ($_ -split "`r")[-1].Trim() } | Where-Object {
        $_ -ne '' -and $_ -notmatch '^[-\\|/]+$' -and $_ -notmatch '[\u2580-\u259F]'
    })
    if ($clean.Count -eq 0) { return '' }
    return (($clean | Select-Object -Last 2) -join ' | ')
}

function Invoke-VdWingetBatch {
    param([object[]]$Apps, [ValidateSet('install', 'uninstall')][string]$Action, $SH)
    $verb = if ($Action -eq 'install') { 'Installing' } else { 'Uninstalling' }
    $done = 0; $failed = 0; $skipped = 0; $rebootNeeded = $false; $i = 0; $total = @($Apps).Count
    if ($total -eq 0) { return }
    foreach ($app in $Apps) {
        $i++
        Set-VdTaskProgress -SH $SH -Text "${verb}: $($app.Name) ($i / $total)" -Percent ([math]::Round((($i - 1) / $total) * 100))
        $wgArgs = if ($Action -eq 'install') {
            @('install', '--id', $app.Id, '-e', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
        } else {
            @('uninstall', '--id', $app.Id, '-e', '--silent', '--accept-source-agreements', '--disable-interactivity', '--force')
        }
        if ($Action -eq 'install' -and $app.Source) { $wgArgs += @('--source', "$($app.Source)") }
        try {
            $res = Invoke-VdNative 'winget.exe' $wgArgs 'UTF8'
            $code = $res.ExitCode
            $status = Get-VdWingetExitStatus -Code $code -Action $Action
            switch ($status) {
                'Success' {
                    $done++
                    Write-VdTaskLog -SH $SH -Text "$(if ($Action -eq 'install') { 'Installed' } else { 'Uninstalled' }): $($app.Name)" -Type 'SUCCESS'
                }
                'RebootRequired' {
                    $done++; $rebootNeeded = $true
                    Write-VdTaskLog -SH $SH -Text "$(if ($Action -eq 'install') { 'Installed' } else { 'Uninstalled' }) (reboot required): $($app.Name)" -Type 'WARN'
                }
                'AlreadyInstalled' {
                    $skipped++
                    Write-VdTaskLog -SH $SH -Text "Already installed: $($app.Name)" -Type 'INFO'
                }
                'NotInstalled' {
                    $skipped++
                    Write-VdTaskLog -SH $SH -Text "Not installed (skipped): $($app.Name)" -Type 'INFO'
                }
                default {
                    $failed++
                    $detail = Get-VdErrorSnippet -Output $res.Output -ErrText $res.Error
                    $suffix = if ($detail) { " - $detail" } else { '' }
                    Write-VdTaskLog -SH $SH -Text "Failed to $Action $($app.Name) (winget exit code $code)$suffix" -Type 'ERROR'
                }
            }
        } catch {
            $failed++
            Write-VdTaskLog -SH $SH -Text "$($app.Name) - $($_.Exception.Message)" -Type 'ERROR'
        }
        Set-VdTaskProgress -SH $SH -Text "${verb}: $($app.Name) ($i / $total)" -Percent ([math]::Round(($i / $total) * 100))
    }
    $summary = "$verb finished: $done succeeded, $failed failed, $skipped skipped."
    if ($rebootNeeded) { $summary += ' Restart required.' }
    Set-VdTaskProgress -SH $SH -Text $summary -Percent 100
    Write-VdTaskLog -SH $SH -Text $summary -Type $(if ($failed -gt 0) { 'WARN' } else { 'INFO' })
}

function Invoke-VdWingetQuery {
    param([ValidateSet('list', 'search')][string]$Kind, [string]$Query, $SH)
    $wgArgs = if ($Kind -eq 'list') {
        @('list', '--accept-source-agreements', '--disable-interactivity')
    } else {
        $cleanQuery = if ($null -eq $Query) { '' } else { ($Query -replace '[\x00-\x1F\x7F]', '').Trim() }
        @('search', '--query', $cleanQuery, '--accept-source-agreements', '--disable-interactivity')
    }
    $r = Invoke-VdNative 'winget.exe' $wgArgs 'UTF8'
    if ($r.ExitCode -ne 0 -and $r.ExitCode -ne $script:VdWingetNoAppsFound) {
        $detail = Get-VdErrorSnippet -Output $r.Output -ErrText $r.Error
        Write-VdTaskLog -SH $SH -Text "Winget $Kind returned exit code $($r.ExitCode)$(if ($detail) { ": $detail" })" -Type 'ERROR'
    }
    @(ConvertFrom-VdWingetTable $r.Output)
}

# ---- tweaks -------------------------------------------------------------------------------

# Apply: snapshot first (skip the tweak if that fails, so Revert can always restore), create
# missing registry keys, run the Do block with ErrorAction Stop and check native exit codes.
# Revert: restore the exact snapshot, or fall back to the generic Undo block.
function Invoke-VdTweakBatch {
    param([object[]]$Tweaks, [ValidateSet('Apply', 'Revert')][string]$Mode, $SH)
    $ErrorActionPreference = 'Stop'
    $count = 0
    $restartExplorer = $false
    foreach ($item in $Tweaks) {
        $tName = $item.Name
        $hadSnap = $false
        $savedNewSnap = $false
        try {
            $global:LASTEXITCODE = 0
            if ($Mode -eq 'Apply') {
                if ($item.State -and (Test-Path $VdStateRoot)) {
                    $hadSnap = ((Get-Item -Path $VdStateRoot).GetValueNames() -contains $tName)
                }
                Save-VdTweakState $tName $item.State
                $savedNewSnap = (-not $hadSnap) -and [bool]$item.State
                foreach ($e in @($item.State)) { if ($e -and $e.Reg -and -not (Test-Path -LiteralPath $e.Reg)) { New-Item -Path $e.Reg -Force | Out-Null } }
                $null = & ([scriptblock]::Create($item.ScriptStr))
                $how = ''
            } else {
                $restored = Restore-VdTweakState $tName
                if ($restored) {
                    $how = ' - original state restored'
                } else {
                    foreach ($e in @($item.State)) { if ($e -and $e.Reg -and -not (Test-Path -LiteralPath $e.Reg)) { New-Item -Path $e.Reg -Force | Out-Null } }
                    $null = & ([scriptblock]::Create($item.ScriptStr))
                    $how = ' - default undo applied (no snapshot)'
                }
            }
            if ($LASTEXITCODE -ne 0) { throw "command exited with code $LASTEXITCODE" }
            $count++
            $needsExp = if ($item.ContainsKey('NeedsExplorerRestart')) { [bool]$item.NeedsExplorerRestart } else { $true }
            if ($needsExp) { $restartExplorer = $true }
            Write-VdTaskLog -SH $SH -Text "$(if ($Mode -eq 'Apply') { 'Applied' } else { 'Reverted' }): $tName$how" -Type 'SUCCESS'
        } catch {
            if ($Mode -eq 'Apply' -and $savedNewSnap -and (Test-Path $VdStateRoot)) {
                Remove-ItemProperty -Path $VdStateRoot -Name $tName -Force -ErrorAction SilentlyContinue
            }
            Write-VdTaskLog -SH $SH -Text "Failed to $($Mode.ToLower()): $tName - $($_.Exception.Message)" -Type 'ERROR'
        }
    }
    if ($count -gt 0 -and $restartExplorer) {
        Write-VdTaskLog -SH $SH -Text 'Refreshing Windows Explorer...' -Type 'INFO'
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 600
        if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) {
            try { Start-Process 'explorer.exe' -ErrorAction SilentlyContinue } catch { Write-Verbose "Explorer restart skipped." }
        }
    }
    return $count
}

# ---- debloat ------------------------------------------------------------------------------

function Invoke-VdDebloat {
    param([object[]]$Items, [bool]$Provisioned, $SH)
    $removed = 0
    if ($PSVersionTable.PSEdition -eq 'Core') {
        try { Import-Module Appx -UseWindowsPowerShell -WarningAction SilentlyContinue -ErrorAction SilentlyContinue } catch { Write-Verbose "Appx compat import skipped." }
    }
    try {
        $allPkgs = @(Get-AppxPackage -ErrorAction Stop | Where-Object { -not $_.NonRemovable -and -not $_.IsFramework })
    } catch {
        Write-VdTaskLog -SH $SH -Text "Could not enumerate installed Store apps: $($_.Exception.Message)" -Type 'ERROR'
        return 0
    }
    $allProv = if ($Provisioned) { @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue) } else { @() }
    $seenPkgs = @{}
    $seenProv = @{}
    foreach ($item in $Items) {
        foreach ($p in $item.Patterns) {
            foreach ($pkg in @($allPkgs | Where-Object { $_.Name -like $p })) {
                if ($seenPkgs.ContainsKey($pkg.PackageFullName)) { continue }
                $seenPkgs[$pkg.PackageFullName] = $true
                try {
                    Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction Stop
                    $removed++
                    Write-VdTaskLog -SH $SH -Text "Removed: $($pkg.Name)" -Type 'SUCCESS'
                } catch {
                    Write-VdTaskLog -SH $SH -Text "Could not remove $($pkg.Name): $($_.Exception.Message)" -Type 'WARN'
                }
            }
            foreach ($prov in @($allProv | Where-Object { $_.DisplayName -like $p })) {
                if ($seenProv.ContainsKey($prov.PackageName)) { continue }
                $seenProv[$prov.PackageName] = $true
                try {
                    Remove-AppxProvisionedPackage -Online -PackageName $prov.PackageName -ErrorAction Stop | Out-Null
                    $removed++
                    Write-VdTaskLog -SH $SH -Text "Removed provisioned package (new users): $($prov.DisplayName)" -Type 'SUCCESS'
                } catch {
                    Write-VdTaskLog -SH $SH -Text "Could not remove provisioned $($prov.DisplayName): $($_.Exception.Message)" -Type 'WARN'
                }
            }
        }
    }
    return $removed
}

# ---- live console -------------------------------------------------------------------------

# Streams a process' stdout into the log line by line; stderr is drained asynchronously.
function Invoke-VdStream {
    param(
        [string]$FileName,
        [string]$Arguments = '',
        [string[]]$ArgList = @(),
        $SH
    )
    $exitCode = $null
    $proc = $null
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $FileName
        $psi.Arguments = if ($ArgList -and $ArgList.Count -gt 0) { Format-VdNativeArgList $ArgList } else { $Arguments }
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        # winget writes UTF-8; sfc writes UTF-16LE; classic tools use the OEM code page
        $encMode = if ($FileName -match '(^|[\\/])winget(\.exe)?$') { 'UTF8' } elseif ($FileName -match '(^|[\\/])sfc(\.exe)?$') { 'UTF16' } else { '' }
        $enc = Get-VdProcessEncoding $encMode
        $psi.StandardOutputEncoding = $enc
        $psi.StandardErrorEncoding = $enc
        $proc = [System.Diagnostics.Process]::Start($psi)
        try { $proc.StandardInput.Close() } catch { Write-Verbose "Stream stdin close skipped." }
        $errTask = $proc.StandardError.ReadToEndAsync()
        while ($null -ne ($line = $proc.StandardOutput.ReadLine())) {
            $line = ($line -replace "`0", '').TrimEnd()
            # drop empty lines and winget/dism progress animation
            if ($line.Trim() -eq '' -or $line.Trim() -match '^[-\\|/]$' -or $line -match '[\u2580-\u259F]') { continue }
            Write-VdTaskRaw -SH $SH -Text $line
        }
        $proc.WaitForExit()
        $errOut = ($errTask.Result -replace "`0", '').Trim()
        if ($errOut) { Write-VdTaskRaw -SH $SH -Text $errOut }
        $exitCode = $proc.ExitCode
    } catch {
        Write-VdTaskRaw -SH $SH -Text "ERROR: $($_.Exception.Message)"
    } finally {
        if ($proc) {
            if (-not $proc.HasExited) { try { $proc.Kill() } catch { Write-Verbose "Stream cleanup kill skipped." } }
            $proc.Dispose()
        }
    }
    $isWinget = ($FileName -match '(^|[\\/])winget(\.exe)?$')
    $status = if ($null -eq $exitCode) {
        'FAILED TO START'
    } elseif ($exitCode -eq 0) {
        'COMPLETED (exit code 0)'
    } elseif ($exitCode -eq 3010) {
        'COMPLETED (restart required, exit code 3010)'
    } elseif ($isWinget -and $exitCode -in @($script:VdWingetUpdateNotApplicable, $script:VdWingetAlreadyInstalled)) {
        'COMPLETED (already up to date)'
    } else {
        "FINISHED WITH ERRORS (exit code $exitCode)"
    }
    Write-VdTaskRaw -SH $SH -Text "`r`n--- PROCESS $status ---"
    return $exitCode
}

# ---- safe temp cleanup --------------------------------------------------------------------

function Clear-VdTempDirectory {
    param([string]$TempPath)
    if ([string]::IsNullOrWhiteSpace($TempPath)) { throw "Refused temp cleanup: target path is empty." }
    if (-not [System.IO.Path]::IsPathRooted($TempPath)) { throw "Refused temp cleanup: path is not rooted ($TempPath)." }
    $full = [System.IO.Path]::GetFullPath($TempPath).TrimEnd('\', '/')
    if ($full.Length -le 3) { throw "Refused temp cleanup: path points to drive root ($full)." }
    if (-not (Test-Path -LiteralPath $full -PathType Container)) { return [pscustomobject]@{ Removed = 0; Skipped = 0 } }
    $rootItem = Get-Item -LiteralPath $full -Force -ErrorAction Stop
    if (($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "Refused temp cleanup: target directory is a reparse point ($full)."
    }

    $removed = 0; $skipped = 0
    foreach ($child in @(Get-ChildItem -LiteralPath $full -Force -ErrorAction SilentlyContinue)) {
        # Never follow NTFS junctions or symlinks when deleting as Administrator
        if (($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            $skipped++
            continue
        }
        # Never remove active VDOWNS scratch folders
        if ($child.Name -like 'VDOWNS_*') {
            $skipped++
            continue
        }
        try {
            if ($child.PSIsContainer) {
                $hasLink = @(Get-ChildItem -LiteralPath $child.FullName -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 }).Count -gt 0
                if ($hasLink) { $skipped++; continue }
            }
            Remove-Item -LiteralPath $child.FullName -Recurse -Force -ErrorAction Stop
            $removed++
        } catch {
            $skipped++
        }
    }
    return [pscustomobject]@{ Removed = $removed; Skipped = $skipped }
}

function New-VdWorkDir([string]$Prefix) {
    $base = if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        Join-Path $env:LOCALAPPDATA "VDOWNS\Temp"
    } elseif (-not [string]::IsNullOrWhiteSpace($env:TEMP)) {
        $env:TEMP
    } else {
        [System.IO.Path]::GetTempPath()
    }
    $dir = Join-Path $base ("VDOWNS_${Prefix}_" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null
    return $dir
}

# ---- backup / restore / Quick Boost -------------------------------------------------------

function Invoke-VdConfigBackup {
    param([string]$DestZip, $SH)
    $tempDir = $null
    $tmpZip = "$DestZip.tmp"
    try {
        $tempDir = New-VdWorkDir 'Backup'
        $backedUp = 0

        # 1. VS Code Settings & Extensions Manifest
        $vscodePath = Join-Path $env:APPDATA "Code\User"
        if (Test-Path -LiteralPath $vscodePath) {
            $vsTarget = Join-Path $tempDir "VSCode_User"
            New-Item -ItemType Directory -Path $vsTarget -Force | Out-Null
            $vsItems = @(Get-ChildItem -LiteralPath $vscodePath -Exclude "workspaceStorage", "globalStorage", "History" -ErrorAction SilentlyContinue)
            if ($vsItems.Count -gt 0) {
                $vsItems | Copy-Item -Destination $vsTarget -Recurse -Force -ErrorAction Stop
                $backedUp++
                Write-VdTaskLog -SH $SH -Text "Backed up VS Code user configurations." -Type "INFO"
            }
        }
        try {
            $codeCmd = Get-Command code -ErrorAction SilentlyContinue
            if ($codeCmd) {
                $r = Invoke-VdNative 'cmd.exe' @('/d', '/c', 'code', '--list-extensions') 'UTF8'
                if ($r.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($r.Output)) {
                    Set-Content -LiteralPath (Join-Path $tempDir "vscode_extensions.txt") -Value $r.Output -Encoding UTF8 -ErrorAction Stop
                    $backedUp++
                    Write-VdTaskLog -SH $SH -Text "Exported VS Code extensions manifest." -Type "INFO"
                }
            }
        } catch { Write-VdTaskLog -SH $SH -Text "Could not export the VS Code extension list: $($_.Exception.Message)" -Type "WARN" }

        # 2. Cursor Settings
        $cursorPath = Join-Path $env:APPDATA "Cursor\User"
        if (Test-Path -LiteralPath $cursorPath) {
            $curTarget = Join-Path $tempDir "Cursor_User"
            New-Item -ItemType Directory -Path $curTarget -Force | Out-Null
            $curItems = @(Get-ChildItem -LiteralPath $cursorPath -Exclude "workspaceStorage", "globalStorage", "History" -ErrorAction SilentlyContinue)
            if ($curItems.Count -gt 0) {
                $curItems | Copy-Item -Destination $curTarget -Recurse -Force -ErrorAction Stop
                $backedUp++
                Write-VdTaskLog -SH $SH -Text "Backed up Cursor user configurations." -Type "INFO"
            }
        }

        # 3. Git Config
        $gitConfig = Join-Path $env:USERPROFILE ".gitconfig"
        if (Test-Path -LiteralPath $gitConfig) {
            Copy-Item -LiteralPath $gitConfig -Destination (Join-Path $tempDir ".gitconfig") -Force -ErrorAction Stop
            $backedUp++
            Write-VdTaskLog -SH $SH -Text "Backed up Git configuration (.gitconfig)." -Type "INFO"
        }

        # 4. PowerShell Profiles ($PROFILE is not set inside a background runspace)
        $docsDir = [Environment]::GetFolderPath('MyDocuments')
        $winPsProfile = Join-Path $docsDir "WindowsPowerShell\Microsoft.PowerShell_profile.ps1"
        $pwshProfile  = Join-Path $docsDir "PowerShell\Microsoft.PowerShell_profile.ps1"
        if (Test-Path -LiteralPath $winPsProfile) {
            Copy-Item -LiteralPath $winPsProfile -Destination (Join-Path $tempDir "Microsoft.PowerShell_profile.ps1") -Force -ErrorAction Stop
            $backedUp++
            Write-VdTaskLog -SH $SH -Text "Backed up Windows PowerShell profile." -Type "INFO"
        }
        if (Test-Path -LiteralPath $pwshProfile) {
            Copy-Item -LiteralPath $pwshProfile -Destination (Join-Path $tempDir "PowerShell7_profile.ps1") -Force -ErrorAction Stop
            $backedUp++
            Write-VdTaskLog -SH $SH -Text "Backed up PowerShell 7 profile." -Type "INFO"
        }

        # 5. Windows Terminal
        $wtPath = Join-Path $env:LOCALAPPDATA "Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json"
        if (Test-Path -LiteralPath $wtPath) {
            Copy-Item -LiteralPath $wtPath -Destination (Join-Path $tempDir "Terminal_settings.json") -Force -ErrorAction Stop
            $backedUp++
            Write-VdTaskLog -SH $SH -Text "Backed up Windows Terminal settings." -Type "INFO"
        }

        # 6. Notepad++
        $nppPath = Join-Path $env:APPDATA "Notepad++"
        if (Test-Path -LiteralPath $nppPath) {
            Copy-Item -LiteralPath $nppPath -Destination (Join-Path $tempDir "NotepadPlusPlus") -Recurse -Force -ErrorAction Stop
            $backedUp++
            Write-VdTaskLog -SH $SH -Text "Backed up Notepad++ settings." -Type "INFO"
        }

        # 7. SSH Config (host mappings only, keys excluded for safety)
        $sshConfig = Join-Path $env:USERPROFILE ".ssh\config"
        if (Test-Path -LiteralPath $sshConfig) {
            $sshTarget = Join-Path $tempDir "SSH_Config"
            New-Item -ItemType Directory -Path $sshTarget -Force | Out-Null
            Copy-Item -LiteralPath $sshConfig -Destination (Join-Path $sshTarget "config") -Force -ErrorAction Stop
            $backedUp++
            Write-VdTaskLog -SH $SH -Text "Backed up SSH host mappings." -Type "INFO"
        }

        if ($backedUp -eq 0 -or @(Get-ChildItem -LiteralPath $tempDir).Count -eq 0) {
            Write-VdTaskLog -SH $SH -Text "No supported developer configurations found to back up. Existing archive untouched." -Type "WARN"
            Show-VdTaskMessage -SH $SH -Text "No supported developer configurations were found on this account." -Title "Nothing to Back Up" -Buttons "OK" -Icon "Warning"
            return
        }

        # Compress to temp file first, then atomically replace destination so failed compress never deletes an existing backup
        Write-VdTaskLog -SH $SH -Text "Compressing developer backup snapshot into ZIP..." -Type "ACTION"
        if (Test-Path -LiteralPath $tmpZip) { Remove-Item -LiteralPath $tmpZip -Force }
        Compress-Archive -Path "$tempDir\*" -DestinationPath $tmpZip -Force -ErrorAction Stop
        Move-Item -LiteralPath $tmpZip -Destination $DestZip -Force -ErrorAction Stop

        Write-VdTaskLog -SH $SH -Text "AppData Developer Backup completed successfully ($backedUp item groups): $DestZip" -Type "SUCCESS"
        Show-VdTaskMessage -SH $SH -Text "AppData configurations backup complete!`nFile: $DestZip" -Title "Backup Complete" -Buttons "OK" -Icon "Information"
    } catch {
        Write-VdTaskLog -SH $SH -Text "Backup failed: $($_.Exception.Message)" -Type "ERROR"
    } finally {
        if (Test-Path -LiteralPath $tmpZip) { Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue }
        if ($tempDir -and (Test-Path -LiteralPath $tempDir)) { Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Invoke-VdConfigRestore {
    param(
        [string]$SrcZip,
        $SH,
        [int]$MaxEntries = 2000,
        [long]$MaxTotalBytes = 536870912
    )
    $tempDir = $null
    $safetyDir = $null
    try {
        $tempDir = New-VdWorkDir 'Restore'
        # Extract manually so no entry can escape the temp folder (zip-slip) or exhaust disk space (zip-bomb)
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $sep = [System.IO.Path]::DirectorySeparatorChar
        $rootFull = [System.IO.Path]::GetFullPath($tempDir).TrimEnd('\', '/') + $sep
        $zip = [System.IO.Compression.ZipFile]::OpenRead($SrcZip)
        try {
            if ($zip.Entries.Count -gt $MaxEntries) {
                throw "Archive contains too many entries ($($zip.Entries.Count) > $MaxEntries); restore aborted."
            }
            [long]$totalUncompressed = 0
            foreach ($entry in $zip.Entries) {
                $totalUncompressed += $entry.Length
                if ($totalUncompressed -gt $MaxTotalBytes) {
                    throw "Archive exceeds maximum safe uncompressed size ($([math]::Round($MaxTotalBytes / 1MB)) MB); restore aborted."
                }
                $target = [System.IO.Path]::GetFullPath((Join-Path $tempDir $entry.FullName))
                if (-not $target.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
                    throw "Unsafe path in archive, restore aborted: $($entry.FullName)"
                }
                if ($entry.FullName.EndsWith('/') -or $entry.FullName.EndsWith('\')) {
                    New-Item -ItemType Directory -Path $target -Force | Out-Null
                    continue
                }
                New-Item -ItemType Directory -Path (Split-Path $target -Parent) -Force | Out-Null
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
            }
        } finally { $zip.Dispose() }

        # Save everything that is about to be overwritten; abort if that fails
        $docsDirSafe = [Environment]::GetFolderPath('MyDocuments')
        $localBase = if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) { $env:LOCALAPPDATA } else { [System.IO.Path]::GetTempPath() }
        $safetyDir = Join-Path $localBase ("VDOWNS\PreRestore_" + (Get-Date -Format 'yyyyMMdd_HHmmss'))
        $currentItems = @(
            @{ Zip = "VSCode_User";                      Path = (Join-Path $env:APPDATA "Code\User"); Dir = $true },
            @{ Zip = "Cursor_User";                      Path = (Join-Path $env:APPDATA "Cursor\User"); Dir = $true },
            @{ Zip = ".gitconfig";                       Path = (Join-Path $env:USERPROFILE ".gitconfig") },
            @{ Zip = "Microsoft.PowerShell_profile.ps1"; Path = (Join-Path $docsDirSafe "WindowsPowerShell\Microsoft.PowerShell_profile.ps1") },
            @{ Zip = "PowerShell7_profile.ps1";          Path = (Join-Path $docsDirSafe "PowerShell\Microsoft.PowerShell_profile.ps1") },
            @{ Zip = "Terminal_settings.json";           Path = (Join-Path $localBase "Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json") },
            @{ Zip = "NotepadPlusPlus";                  Path = (Join-Path $env:APPDATA "Notepad++"); Dir = $true },
            @{ Zip = "SSH_Config";                       Path = (Join-Path $env:USERPROFILE ".ssh\config") }
        )
        $saved = 0
        foreach ($ci in $currentItems) {
            if (-not (Test-Path -LiteralPath (Join-Path $tempDir $ci.Zip)) -or -not (Test-Path -LiteralPath $ci.Path)) { continue }
            $dest = Join-Path $safetyDir $ci.Zip
            if ($ci.Dir) {
                New-Item -ItemType Directory -Path $dest -Force -ErrorAction Stop | Out-Null
                $existing = @(Get-ChildItem -LiteralPath $ci.Path -Exclude "workspaceStorage", "globalStorage", "History" -ErrorAction SilentlyContinue)
                if ($existing.Count -gt 0) { $existing | Copy-Item -Destination $dest -Recurse -Force -ErrorAction Stop }
            } else {
                New-Item -ItemType Directory -Path (Split-Path $dest -Parent) -Force -ErrorAction Stop | Out-Null
                Copy-Item -LiteralPath $ci.Path -Destination $dest -Force -ErrorAction Stop
            }
            $saved++
        }
        if ($saved -gt 0) { Write-VdTaskLog -SH $SH -Text "Current settings saved before restore: $safetyDir" -Type "INFO" }

        # Restore VS Code
        $vsSrc = Join-Path $tempDir "VSCode_User"
        if ((Test-Path -LiteralPath $vsSrc) -and @(Get-ChildItem -LiteralPath $vsSrc).Count -gt 0) {
            $vscodeDest = Join-Path $env:APPDATA "Code\User"
            New-Item -ItemType Directory -Path $vscodeDest -Force -ErrorAction Stop | Out-Null
            Get-ChildItem -LiteralPath $vsSrc | Copy-Item -Destination $vscodeDest -Recurse -Force -ErrorAction Stop
            Write-VdTaskLog -SH $SH -Text "Restored VS Code configurations." -Type "SUCCESS"
        }

        # Restore Git Config
        $gitSrc = Join-Path $tempDir ".gitconfig"
        if (Test-Path -LiteralPath $gitSrc) {
            Copy-Item -LiteralPath $gitSrc -Destination (Join-Path $env:USERPROFILE ".gitconfig") -Force -ErrorAction Stop
            Write-VdTaskLog -SH $SH -Text "Restored Git configuration." -Type "SUCCESS"
        }

        # Restore Cursor
        $curSrc = Join-Path $tempDir "Cursor_User"
        if ((Test-Path -LiteralPath $curSrc) -and @(Get-ChildItem -LiteralPath $curSrc).Count -gt 0) {
            $cursorDest = Join-Path $env:APPDATA "Cursor\User"
            New-Item -ItemType Directory -Path $cursorDest -Force -ErrorAction Stop | Out-Null
            Get-ChildItem -LiteralPath $curSrc | Copy-Item -Destination $cursorDest -Recurse -Force -ErrorAction Stop
            Write-VdTaskLog -SH $SH -Text "Restored Cursor configurations." -Type "SUCCESS"
        }

        # Restore PowerShell Profiles ($PROFILE is not set inside a background runspace)
        $docsDir = [Environment]::GetFolderPath('MyDocuments')
        $profileMap = @(
            @{ Src = "Microsoft.PowerShell_profile.ps1"; Dest = Join-Path $docsDir "WindowsPowerShell\Microsoft.PowerShell_profile.ps1"; Label = "Windows PowerShell" },
            @{ Src = "PowerShell7_profile.ps1";          Dest = Join-Path $docsDir "PowerShell\Microsoft.PowerShell_profile.ps1";        Label = "PowerShell 7" }
        )
        foreach ($pm in $profileMap) {
            $srcFile = Join-Path $tempDir $pm.Src
            if (Test-Path -LiteralPath $srcFile) {
                New-Item -ItemType Directory -Path (Split-Path $pm.Dest -Parent) -Force -ErrorAction Stop | Out-Null
                Copy-Item -LiteralPath $srcFile -Destination $pm.Dest -Force -ErrorAction Stop
                Write-VdTaskLog -SH $SH -Text "Restored $($pm.Label) profile." -Type "SUCCESS"
            }
        }

        # Restore Windows Terminal
        $wtSrc = Join-Path $tempDir "Terminal_settings.json"
        if (Test-Path -LiteralPath $wtSrc) {
            $wtDest = Join-Path $localBase "Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState"
            if (Test-Path -LiteralPath $wtDest) {
                Copy-Item -LiteralPath $wtSrc -Destination (Join-Path $wtDest "settings.json") -Force -ErrorAction Stop
                Write-VdTaskLog -SH $SH -Text "Restored Windows Terminal settings." -Type "SUCCESS"
            }
        }

        # Restore Notepad++
        $nppSrc = Join-Path $tempDir "NotepadPlusPlus"
        if ((Test-Path -LiteralPath $nppSrc) -and @(Get-ChildItem -LiteralPath $nppSrc).Count -gt 0) {
            $nppDest = Join-Path $env:APPDATA "Notepad++"
            New-Item -ItemType Directory -Path $nppDest -Force -ErrorAction Stop | Out-Null
            Get-ChildItem -LiteralPath $nppSrc | Copy-Item -Destination $nppDest -Recurse -Force -ErrorAction Stop
            Write-VdTaskLog -SH $SH -Text "Restored Notepad++ settings." -Type "SUCCESS"
        }

        # Restore SSH Config
        $sshSrc = Join-Path $tempDir "SSH_Config\config"
        if (Test-Path -LiteralPath $sshSrc) {
            $sshDir = Join-Path $env:USERPROFILE ".ssh"
            New-Item -ItemType Directory -Path $sshDir -Force -ErrorAction Stop | Out-Null
            Copy-Item -LiteralPath $sshSrc -Destination (Join-Path $sshDir "config") -Force -ErrorAction Stop
            Write-VdTaskLog -SH $SH -Text "Restored SSH host configurations." -Type "SUCCESS"
        }

        # Optional VS Code Extension Reinstall (reject local .vsix files and check exit codes)
        $extFile = Join-Path $tempDir "vscode_extensions.txt"
        if (Test-Path -LiteralPath $extFile) {
            $codeCmd = Get-Command code -ErrorAction SilentlyContinue
            if ($codeCmd) {
                Write-VdTaskLog -SH $SH -Text "Reinstalling backed up VS Code extensions..." -Type "ACTION"
                $exts = @(Get-Content -LiteralPath $extFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
                foreach ($ext in $exts) {
                    if ($ext -match '\.vsix$' -or $ext -notmatch '^[A-Za-z0-9][A-Za-z0-9\-]*\.[A-Za-z0-9][A-Za-z0-9\-\.]*$') {
                        Write-VdTaskLog -SH $SH -Text "Skipped invalid extension id: $ext" -Type "WARN"
                        continue
                    }
                    Write-VdTaskLog -SH $SH -Text "Installing extension: $ext" -Type "INFO"
                    $r = Invoke-VdNative 'cmd.exe' @('/d', '/c', 'code', '--install-extension', $ext, '--force') 'UTF8'
                    if ($r.ExitCode -ne 0) {
                        Write-VdTaskLog -SH $SH -Text "Failed to install extension $ext (exit code $($r.ExitCode))" -Type "WARN"
                    }
                }
            }
        }

        Write-VdTaskLog -SH $SH -Text "AppData Developer Restore completed successfully!" -Type "SUCCESS"
        Show-VdTaskMessage -SH $SH -Text "Developer configurations restored successfully!" -Title "Restore Complete" -Buttons "OK" -Icon "Information"
    } catch {
        $safetyNote = if ($safetyDir -and (Test-Path -LiteralPath $safetyDir)) { " Previous files remain backed up at: $safetyDir" } else { "" }
        Write-VdTaskLog -SH $SH -Text "Restore failed: $($_.Exception.Message)$safetyNote" -Type "ERROR"
    } finally {
        if ($tempDir -and (Test-Path -LiteralPath $tempDir)) { Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Invoke-VdPrimeBoost {
    param($SH)
    $sysDrive = if ($env:SystemDrive) { "$($env:SystemDrive)\" } else { "C:\" }
    $uiChanged = $false
    try {
        Write-VdTaskLog -SH $SH -Text "[1/6] Creating System Restore Point..." -Type "ACTION"
        try {
            Enable-ComputerRestore -Drive $sysDrive -ErrorAction Stop
            $rpReg = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore"
            $seqBefore = (Get-ItemProperty -Path $rpReg -Name "LastSequenceNumber" -ErrorAction SilentlyContinue).LastSequenceNumber
            Checkpoint-Computer -Description "VDOWNS_PrimeBoost" -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop
            $seqAfter = (Get-ItemProperty -Path $rpReg -Name "LastSequenceNumber" -ErrorAction SilentlyContinue).LastSequenceNumber
            if ($null -ne $seqBefore -and $seqAfter -eq $seqBefore) {
                Write-VdTaskLog -SH $SH -Text "Restore Point skipped by Windows (a restore point was already created within the last 24 hours)." -Type "WARN"
            } else {
                Write-VdTaskLog -SH $SH -Text "System Restore Point created." -Type "SUCCESS"
            }
        } catch { Write-VdTaskLog -SH $SH -Text "Restore Point skipped: $($_.Exception.Message)" -Type "WARN" }

        Write-VdTaskLog -SH $SH -Text "[2/6] Disabling Windows Telemetry & Advertising ID..." -Type "ACTION"
        try {
            Save-VdTweakState "Disable Telemetry" @(@{ Svc = "DiagTrack" }, @{ Reg = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection"; Name = "AllowTelemetry" })
            Save-VdTweakState "Disable Ad ID" @(@{ Reg = "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo"; Name = "Enabled" })
            foreach ($k in @("HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection", "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo")) {
                if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force -ErrorAction Stop | Out-Null }
            }
            Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection" -Name "AllowTelemetry" -Value 0 -Type DWord -Force -ErrorAction Stop
            Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo" -Name "Enabled" -Value 0 -Type DWord -Force -ErrorAction Stop
            if (Get-Service -Name "DiagTrack" -ErrorAction SilentlyContinue) {
                Stop-Service -Name "DiagTrack" -Force -ErrorAction Stop
                Set-Service -Name "DiagTrack" -StartupType Disabled -ErrorAction Stop
            }
            Write-VdTaskLog -SH $SH -Text "Telemetry & Advertising ID disabled (snapshot saved for Revert)." -Type "SUCCESS"
        } catch { Write-VdTaskLog -SH $SH -Text "Telemetry step partially skipped: $($_.Exception.Message)" -Type "WARN" }

        Write-VdTaskLog -SH $SH -Text "[3/6] Disabling Xbox GameDVR background recording..." -Type "ACTION"
        try {
            Save-VdTweakState "Disable Game DVR" @(
                @{ Reg = "HKCU:\System\GameConfigStore"; Name = "GameDVR_Enabled" },
                @{ Reg = "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR"; Name = "AppCaptureEnabled" },
                @{ Reg = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR"; Name = "AllowGameDVR" }
            )
            foreach ($k in @("HKCU:\System\GameConfigStore", "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR", "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR")) {
                if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force -ErrorAction Stop | Out-Null }
            }
            Set-ItemProperty -Path "HKCU:\System\GameConfigStore" -Name "GameDVR_Enabled" -Value 0 -Type DWord -Force -ErrorAction Stop
            Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR" -Name "AppCaptureEnabled" -Value 0 -Type DWord -Force -ErrorAction Stop
            Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR" -Name "AllowGameDVR" -Value 0 -Type DWord -Force -ErrorAction Stop
            Write-VdTaskLog -SH $SH -Text "Game DVR disabled (snapshot saved for Revert)." -Type "SUCCESS"
        } catch { Write-VdTaskLog -SH $SH -Text "Game DVR step skipped: $($_.Exception.Message)" -Type "WARN" }

        Write-VdTaskLog -SH $SH -Text "[4/6] Disabling SysMain Superfetch..." -Type "ACTION"
        try {
            Save-VdTweakState "Disable SysMain" @(@{ Svc = "SysMain" })
            if (Get-Service -Name "SysMain" -ErrorAction SilentlyContinue) {
                Stop-Service -Name "SysMain" -Force -ErrorAction Stop
                Set-Service -Name "SysMain" -StartupType Disabled -ErrorAction Stop
            }
            Write-VdTaskLog -SH $SH -Text "SysMain disabled (snapshot saved for Revert)." -Type "SUCCESS"
        } catch { Write-VdTaskLog -SH $SH -Text "SysMain step skipped: $($_.Exception.Message)" -Type "WARN" }

        Write-VdTaskLog -SH $SH -Text "[5/6] Applying Dark Mode & Showing File Extensions..." -Type "ACTION"
        try {
            Save-VdTweakState "Dark Mode (System)" @(@{ Reg = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize"; Name = "SystemUsesLightTheme" })
            Save-VdTweakState "Dark Mode (Apps)" @(@{ Reg = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize"; Name = "AppsUseLightTheme" })
            Save-VdTweakState "Show File Extensions" @(@{ Reg = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "HideFileExt" })
            foreach ($k in @("HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize", "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced")) {
                if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force -ErrorAction Stop | Out-Null }
            }
            Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name "SystemUsesLightTheme" -Value 0 -Type DWord -Force -ErrorAction Stop
            Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name "AppsUseLightTheme" -Value 0 -Type DWord -Force -ErrorAction Stop
            Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "HideFileExt" -Value 0 -Type DWord -Force -ErrorAction Stop
            $uiChanged = $true
            Write-VdTaskLog -SH $SH -Text "Dark Mode & File Extensions applied (snapshots saved for Revert)." -Type "SUCCESS"
        } catch { Write-VdTaskLog -SH $SH -Text "UI preferences step skipped: $($_.Exception.Message)" -Type "WARN" }

        Write-VdTaskLog -SH $SH -Text "[6/6] Safely purging Temporary File Caches..." -Type "ACTION"
        try {
            $cleanRes = Clear-VdTempDirectory -TempPath $env:TEMP
            Write-VdTaskLog -SH $SH -Text "Temp cleanup finished ($($cleanRes.Removed) removed, $($cleanRes.Skipped) skipped)." -Type "SUCCESS"
        } catch { Write-VdTaskLog -SH $SH -Text "Temp cleanup skipped: $($_.Exception.Message)" -Type "WARN" }

        if ($uiChanged) {
            Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 600
            if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) {
                try { Start-Process 'explorer.exe' -ErrorAction SilentlyContinue } catch { Write-Verbose "Explorer restart skipped." }
            }
        }

        Write-VdTaskLog -SH $SH -Text "Prime 1-Click Optimization finished. All tweak changes are reversible from System Tweaks." -Type "SUCCESS"
    } catch {
        Write-VdTaskLog -SH $SH -Text "Optimization error: $($_.Exception.Message)" -Type "ERROR"
    }
}
