# =============================================================================
# 13C. DNS OPTIMIZER & LATENCY BENCHMARK
# =============================================================================
function Get-ActivePhysicalAdapter {
    $excludePattern = "Virtual|Hyper-V|Loopback|WSL|VPN|TAP|PANGP|WireGuard|Tailscale|ZeroTier|Wintun|CloudflareWARP|NordLynx|VMware|VMnet|AnyConnect|Hamachi|Bluetooth"
    $phys = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" -and $_.InterfaceDescription -notmatch $excludePattern })
    if ($phys.Count -gt 0) { return $phys }
    # Fallback for VMs whose sole primary NIC is virtual
    @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" -and $_.InterfaceDescription -notmatch $excludePattern })
}

function Update-ActiveDnsAdapterLabel {
    try {
        $actAdapters = Get-ActivePhysicalAdapter
        if ($lblActiveDnsAdapter) {
            $lblActiveDnsAdapter.Text = if ($actAdapters.Count -gt 0) { "Active: " + (($actAdapters | ForEach-Object { $_.Name }) -join ", ") } else { "Active: None detected" }
        }
    } catch { Write-Verbose "Active adapter label not updated: $($_.Exception.Message)" }
}

# IPv4 and IPv6 are kept separate so IPv6-disabled adapters still apply IPv4 DNS cleanly
$script:DnsProviders = [ordered]@{
    "Cloudflare (1.1.1.1 / 1.0.0.1) - Privacy & Low Latency"        = @{ V4 = @("1.1.1.1", "1.0.0.1");           V6 = @("2606:4700:4700::1111", "2606:4700:4700::1001") }
    "Google Public DNS (8.8.8.8 / 8.8.4.4) - Fast & Reliable"        = @{ V4 = @("8.8.8.8", "8.8.4.4");           V6 = @("2001:4860:4860::8888", "2001:4860:4860::8844") }
    "AdGuard DNS (94.140.14.14 / 94.140.15.15) - Ad & Tracker Block" = @{ V4 = @("94.140.14.14", "94.140.15.15"); V6 = @("2a10:50c0::ad1:ff", "2a10:50c0::ad2:ff") }
    "Quad9 (9.9.9.9 / 149.112.112.112) - Malware Threat Protection"  = @{ V4 = @("9.9.9.9", "149.112.112.112");   V6 = @("2620:fe::fe", "2620:fe::9") }
}

if ($cbDnsProvider) {
    $cbDnsProvider.Items.Clear()
    foreach ($k in $script:DnsProviders.Keys) { [void]$cbDnsProvider.Items.Add($k) }
    $cbDnsProvider.SelectedIndex = 0
}

Update-ActiveDnsAdapterLabel

if ($btnApplyDns) {
    $btnApplyDns.Add_Click({
        $adapters = Get-ActivePhysicalAdapter
        Update-ActiveDnsAdapterLabel
        if ($adapters.Count -eq 0) {
            Write-AppLog "No active physical network adapter detected." "ERROR"
            [System.Windows.MessageBox]::Show("No active physical network adapter detected.", "DNS", "OK", "Warning") | Out-Null
            return
        }
        $selectedKey = $cbDnsProvider.SelectedItem
        $provider = $script:DnsProviders[$selectedKey]
        if (-not $provider) { return }
        $ok = @(); $failed = @(); $appliedList = @()
        foreach ($a in $adapters) {
            $ipv6On = $false
            try {
                $b6 = Get-NetAdapterBinding -Name $a.Name -ComponentID 'ms_tcpip6' -ErrorAction SilentlyContinue
                $ipv6On = [bool]($b6 -and $b6.Enabled)
            } catch { $ipv6On = $false }

            $servers = if ($ipv6On) { @($provider.V4) + @($provider.V6) } else { @($provider.V4) }
            try {
                Set-DnsClientServerAddress -InterfaceIndex $a.InterfaceIndex -ServerAddresses $servers -ErrorAction Stop
                $ok += "$($a.Name)$(if ($ipv6On) { ' (IPv4+IPv6)' } else { ' (IPv4)' })"
                $appliedList = $servers
            } catch {
                # Fallback to IPv4-only if dual-stack call fails on an adapter
                if ($ipv6On) {
                    try {
                        Set-DnsClientServerAddress -InterfaceIndex $a.InterfaceIndex -ServerAddresses $provider.V4 -ErrorAction Stop
                        $ok += "$($a.Name) (IPv4 only)"
                        $appliedList = $provider.V4
                        Write-AppLog "IPv6 DNS skipped on '$($a.Name)'; applied IPv4 only." "WARN"
                    } catch {
                        $failed += "$($a.Name): $($_.Exception.Message)"
                    }
                } else {
                    $failed += "$($a.Name): $($_.Exception.Message)"
                }
            }
        }
        try { Clear-DnsClientCache -ErrorAction Stop } catch { Write-AppLog "Could not flush the DNS cache: $($_.Exception.Message)" "WARN" }
        if ($ok.Count -gt 0) { Write-AppLog "DNS set to $selectedKey on: $($ok -join ', ')." "SUCCESS" }
        foreach ($f in $failed) { Write-AppLog "DNS change failed on $f" "ERROR" }
        $shownServers = if ($appliedList.Count -gt 0) { $appliedList } else { $provider.V4 }
        $summary = if ($failed.Count -eq 0) { "DNS updated on: $($ok -join ', ')" } else { "Updated: $($ok -join ', ')`nFailed: $($failed.Count) adapter(s) - see the log." }
        [System.Windows.MessageBox]::Show("$summary`n`nServers:`n$($shownServers -join "`n")", "DNS", "OK", $(if ($failed.Count -eq 0) { "Information" } else { "Warning" })) | Out-Null
    })
}

if ($btnResetDns) {
    $btnResetDns.Add_Click({
        $adapters = Get-ActivePhysicalAdapter
        Update-ActiveDnsAdapterLabel
        if ($adapters.Count -eq 0) {
            Write-AppLog "No active physical network adapter detected." "ERROR"
            [System.Windows.MessageBox]::Show("No active physical network adapter detected.", "DNS Reset", "OK", "Warning") | Out-Null
            return
        }
        $ok = @(); $failed = @()
        foreach ($a in $adapters) {
            try {
                Set-DnsClientServerAddress -InterfaceIndex $a.InterfaceIndex -ResetServerAddresses -ErrorAction Stop
                $ok += $a.Name
                Write-AppLog "DNS on '$($a.Name)' reset to automatic (DHCP)." "SUCCESS"
            } catch {
                $failed += "$($a.Name): $($_.Exception.Message)"
                Write-AppLog "DNS reset failed on '$($a.Name)': $($_.Exception.Message)" "ERROR"
            }
        }
        try { Clear-DnsClientCache -ErrorAction Stop } catch { Write-AppLog "Could not flush the DNS cache: $($_.Exception.Message)" "WARN" }
        $summary = if ($failed.Count -eq 0) { "DNS reset to automatic (DHCP) on: $($ok -join ', ')" } else { "Reset: $($ok -join ', ')`nFailed: $($failed.Count) adapter(s) - see the log." }
        [System.Windows.MessageBox]::Show($summary, "DNS Reset", "OK", $(if ($failed.Count -eq 0) { "Information" } else { "Warning" })) | Out-Null
    })
}

if ($btnPingDns) {
    $btnPingDns.Add_Click({
        $btnPingDns.IsEnabled = $false
        Write-AppLog "Starting DNS lookup benchmark in the background..." "ACTION"
        Start-PSStreamingCommand -PSScript @'
#@include lib/DnsBenchmark.ps1
'@ -OnComplete {
            if ($btnPingDns) { $btnPingDns.IsEnabled = $true }
        }
    })
}
