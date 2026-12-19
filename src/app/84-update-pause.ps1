# =============================================================================
# 13F. WINDOWS UPDATE DEFERRAL CONTROLS
# =============================================================================
if ($btnPauseUpdates) {
    $btnPauseUpdates.Add_Click({
        $res = [System.Windows.MessageBox]::Show("Do you want to pause Windows Updates for 35 days?`n(Registry: PauseQualityUpdates, PauseFeatureUpdates & FlightSettingsMaxPauseDays)", "Pause Updates", "YesNo", "Question")
        if ($res -eq [System.Windows.MessageBoxResult]::Yes) {
            $inv = [System.Globalization.CultureInfo]::InvariantCulture
            $utcNow = [DateTime]::UtcNow
            $now = $utcNow.ToString("yyyy-MM-ddTHH:mm:ssZ", $inv)
            $end = $utcNow.AddDays(35).ToString("yyyy-MM-ddTHH:mm:ssZ", $inv)
            $wuPath = "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings"
            try {
                if (-not (Test-Path -LiteralPath $wuPath)) { New-Item -Path $wuPath -Force -ErrorAction Stop | Out-Null }
                New-ItemProperty -Path $wuPath -Name "FlightSettingsMaxPauseDays" -Value 35 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
                foreach ($pair in @(
                    @("PauseUpdatesStartTime", $now),
                    @("PauseUpdatesExpiryTime", $end),
                    @("PauseFeatureUpdatesStartTime", $now),
                    @("PauseFeatureUpdatesEndTime", $end),
                    @("PauseQualityUpdatesStartTime", $now),
                    @("PauseQualityUpdatesEndTime", $end)
                )) {
                    New-ItemProperty -Path $wuPath -Name $pair[0] -Value $pair[1] -PropertyType String -Force -ErrorAction Stop | Out-Null
                }
                Write-AppLog "Windows Updates paused for 35 days until: $end" "SUCCESS"
                [System.Windows.MessageBox]::Show("Windows Updates paused until:`n$end", "Updates Paused", "OK", "Information")
            } catch {
                Write-AppLog "Could not pause Windows Updates: $($_.Exception.Message)" "ERROR"
                [System.Windows.MessageBox]::Show("Could not pause Windows Updates:`n$($_.Exception.Message)", "Error", "OK", "Error")
            }
        }
    })
}

if ($btnResumeUpdates) {
    $btnResumeUpdates.Add_Click({
        $wuPath = "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings"
        $props = @(
            "FlightSettingsMaxPauseDays",
            "PauseUpdatesStartTime",
            "PauseUpdatesExpiryTime",
            "PauseFeatureUpdatesStartTime",
            "PauseFeatureUpdatesEndTime",
            "PauseQualityUpdatesStartTime",
            "PauseQualityUpdatesEndTime"
        )
        try {
            if (Test-Path -LiteralPath $wuPath) {
                $existing = (Get-Item -LiteralPath $wuPath -ErrorAction Stop).GetValueNames()
                foreach ($p in $props) {
                    if ($existing -contains $p) {
                        Remove-ItemProperty -LiteralPath $wuPath -Name $p -Force -ErrorAction Stop
                    }
                }
            }
            Write-AppLog "Windows Updates resumed. Standard automatic checks active." "SUCCESS"
            [System.Windows.MessageBox]::Show("Windows Updates resumed to normal automatic checks.", "Updates Resumed", "OK", "Information")
        } catch {
            Write-AppLog "Could not resume Windows Updates: $($_.Exception.Message)" "ERROR"
            [System.Windows.MessageBox]::Show("Could not resume Windows Updates:`n$($_.Exception.Message)", "Error", "OK", "Error")
        }
    })
}
