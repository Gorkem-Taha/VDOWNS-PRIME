# =============================================================================
# 12. UPDATE & REPAIR CENTER
# =============================================================================
if ($btnUpdateApps) {
    $btnUpdateApps.Add_Click({
        if (-not (Test-WingetAvailable)) { return }
        $btnUpdateApps.IsEnabled = $false
        Write-AppLog "Starting: Update All Apps..." "ACTION"
        Start-StreamingCommand -FileName "winget" -ArgList @('upgrade', '--all', '--silent', '--include-unknown', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity') -OnComplete {
            if ($btnUpdateApps) { $btnUpdateApps.IsEnabled = $true }
        }
    })
}

# PSWindowsUpdate: pinned version, Authenticode-verified before import (runs in the child powershell.exe)
$script:PSWUBootstrap = @'
#@include lib/PSWUBootstrap.ps1
'@

if ($btnUpdateWindows) {
    $btnUpdateWindows.Add_Click({
        $res = [System.Windows.MessageBox]::Show("Search for and install available Windows Updates now?", "Windows Update", "YesNo", "Question")
        if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }
        $btnUpdateWindows.IsEnabled = $false
        Write-AppLog "Starting: Windows Update..." "ACTION"
        $wuScript = $script:PSWUBootstrap + "`r`nGet-WindowsUpdate -Install -AcceptAll -IgnoreReboot`r`nif (Get-WURebootStatus -Silent) { Write-Output 'A system restart is required to finish installing updates.'; exit 3010 }"
        Start-PSStreamingCommand -PSScript $wuScript -OnComplete {
            param($result)
            if ($btnUpdateWindows) { $btnUpdateWindows.IsEnabled = $true }
            $code = @($result) | Select-Object -Last 1
            if ($code -eq 3010) { [System.Windows.MessageBox]::Show("Windows Updates installed. A restart is required.", "Restart Required", "OK", "Information") | Out-Null }
        }
    })
}

if ($btnUpdateDrivers) {
    $btnUpdateDrivers.Add_Click({
        $res = [System.Windows.MessageBox]::Show("Search for and install available hardware driver updates via Windows Update?", "Driver Updates", "YesNo", "Question")
        if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }
        $btnUpdateDrivers.IsEnabled = $false
        Write-AppLog "Starting: Driver Updates..." "ACTION"
        $drvScript = $script:PSWUBootstrap + "`r`nGet-WindowsUpdate -UpdateType Driver -Install -AcceptAll -IgnoreReboot`r`nif (Get-WURebootStatus -Silent) { Write-Output 'A system restart is required to finish installing driver updates.'; exit 3010 }"
        Start-PSStreamingCommand -PSScript $drvScript -OnComplete {
            param($result)
            if ($btnUpdateDrivers) { $btnUpdateDrivers.IsEnabled = $true }
            $code = @($result) | Select-Object -Last 1
            if ($code -eq 3010) { [System.Windows.MessageBox]::Show("Driver updates installed. A restart is required.", "Restart Required", "OK", "Information") | Out-Null }
        }
    })
}

if ($btnUpdateStore) {
    $btnUpdateStore.Add_Click({
        if (-not (Test-WingetAvailable)) { return }
        $btnUpdateStore.IsEnabled = $false
        Write-AppLog "Starting: MS Store Updates..." "ACTION"
        Start-StreamingCommand -FileName "winget" -ArgList @('upgrade', '--all', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--source', 'msstore', '--include-unknown', '--disable-interactivity') -OnComplete {
            if ($btnUpdateStore) { $btnUpdateStore.IsEnabled = $true }
        }
    })
}

if ($btnRepairSfc) {
    $btnRepairSfc.Add_Click({
        $btnRepairSfc.IsEnabled = $false
        Write-AppLog "Starting: SFC Scan..." "ACTION"
        Start-StreamingCommand -FileName "sfc" -ArgList @('/scannow') -OnComplete {
            if ($btnRepairSfc) { $btnRepairSfc.IsEnabled = $true }
        }
    })
}

if ($btnRepairDism) {
    $btnRepairDism.Add_Click({
        $btnRepairDism.IsEnabled = $false
        Write-AppLog "Starting: DISM Repair..." "ACTION"
        Start-StreamingCommand -FileName "dism" -ArgList @('/Online', '/Cleanup-Image', '/RestoreHealth') -OnComplete {
            if ($btnRepairDism) { $btnRepairDism.IsEnabled = $true }
        }
    })
}

if ($btnResetNetwork) {
    $btnResetNetwork.Add_Click({
        $res = [System.Windows.MessageBox]::Show("This will flush DNS, reset Winsock and reset the TCP/IP stack (static IP/DNS settings may be cleared and a reboot is recommended).`nContinue?", "Reset Network Stack", "YesNo", "Warning")
        if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }
        $btnResetNetwork.IsEnabled = $false
        Write-AppLog "Starting: Network Reset..." "ACTION"
        $netScript = @'
$failed = 0
ipconfig /flushdns; if ($LASTEXITCODE -ne 0) { $failed++ }
netsh winsock reset; if ($LASTEXITCODE -ne 0) { $failed++ }
netsh int ip reset; if ($LASTEXITCODE -ne 0) { $failed++ }
if ($failed -gt 0) { Write-Host "Network reset finished with $failed error(s)."; exit 1 }
Write-Host "Network stack reset complete. Please reboot."
exit 0
'@
        Start-PSStreamingCommand -PSScript $netScript -OnComplete {
            if ($btnResetNetwork) { $btnResetNetwork.IsEnabled = $true }
        }
    })
}

if ($btnFixUpdates) {
    $btnFixUpdates.Add_Click({
        $result = [System.Windows.MessageBox]::Show("This will stop Windows Update services, archive SoftwareDistribution and catroot2 to timestamped .bak folders, and restart the services.`nContinue?", "Emergency Fix", "YesNo", "Warning")
        if ($result -ne [System.Windows.MessageBoxResult]::Yes) { return }
        $btnFixUpdates.IsEnabled = $false
        Write-AppLog "Starting: Emergency WU Fix..." "WARN"
        $fixScript = @'
$ErrorActionPreference = 'Stop'
$svcs = @('wuauserv', 'cryptSvc', 'bits', 'msiserver', 'UsoSvc', 'DoSvc')
$wasRunning = @()
$failed = 0
try {
    foreach ($s in $svcs) {
        $obj = Get-Service -Name $s -ErrorAction SilentlyContinue
        if ($obj -and $obj.Status -eq 'Running') {
            $wasRunning += $s
            try { Stop-Service -Name $s -Force -ErrorAction Stop } catch { Write-Host "Warning stopping ${s}: $($_.Exception.Message)" }
        }
    }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    foreach ($dir in @((Join-Path $env:SystemRoot 'SoftwareDistribution'), (Join-Path $env:SystemRoot 'System32\catroot2'))) {
        if (Test-Path -LiteralPath $dir) {
            $bak = "${dir}.bak_${stamp}"
            try {
                Rename-Item -LiteralPath $dir -NewName (Split-Path $bak -Leaf) -ErrorAction Stop
                Write-Host "Archived $dir -> $bak"
            } catch {
                $failed++
                Write-Host "FAILED to archive ${dir}: $($_.Exception.Message)"
            }
        }
    }
} finally {
    foreach ($s in $wasRunning) {
        try { Start-Service -Name $s -ErrorAction Stop } catch { Write-Host "Warning restarting ${s}: $($_.Exception.Message)" }
    }
}
if ($failed -gt 0) { Write-Host "WU reset finished with $failed error(s)."; exit 1 }
Write-Host "WU components successfully reset."
exit 0
'@
        Start-PSStreamingCommand -PSScript $fixScript -OnComplete {
            if ($btnFixUpdates) { $btnFixUpdates.IsEnabled = $true }
        }
    })
}
