$VdStateRoot = 'HKCU:\Software\VDOWNS\TweakState'
$VdUltimatePlanGuid = 'c4e0702f-b217-4220-b268-5cbd645bac82'

function Get-VdRegSnapshot([string]$Path, [string]$Name) {
    $keyExisted = [bool](Test-Path -LiteralPath $Path)
    $snap = @{ Path = $Path; Name = $Name; Exists = $false; KeyExisted = $keyExisted }
    if ($keyExisted) {
        $key = Get-Item -LiteralPath $Path
        if ($key.GetValueNames() -contains $Name) {
            $snap.Exists = $true
            $snap.Kind = $key.GetValueKind($Name).ToString()
            $val = $key.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
            if ($val -is [byte[]] -or $snap.Kind -eq 'Binary') { $snap.Value = [Convert]::ToBase64String([byte[]]$val); $snap.IsBase64 = $true }
            elseif ($snap.Kind -eq 'MultiString') { $snap.Value = @($val | ForEach-Object { [string]$_ }) }
            else { $snap.Value = $val }
        }
    }
    $snap
}

function Restore-VdRegSnapshot($Snap) {
    if (-not $Snap) { return }
    if ($Snap.Exists) {
        if (-not (Test-Path -LiteralPath $Snap.Path)) { New-Item -Path $Snap.Path -Force | Out-Null }
        $v = $Snap.Value
        if ($Snap.IsBase64) { $v = [Convert]::FromBase64String($v) }
        elseif ($Snap.Kind -eq 'MultiString') {
            if ($v -is [pscustomobject] -and $v.PSObject.Properties['value']) { $v = $v.value }
            $v = [string[]]@($v)
        }
        New-ItemProperty -LiteralPath $Snap.Path -Name $Snap.Name -Value $v -PropertyType $Snap.Kind -Force -ErrorAction Stop | Out-Null
    } elseif (Test-Path -LiteralPath $Snap.Path) {
        $key = Get-Item -LiteralPath $Snap.Path -ErrorAction SilentlyContinue
        if ($key -and ($key.GetValueNames() -contains $Snap.Name)) {
            Remove-ItemProperty -LiteralPath $Snap.Path -Name $Snap.Name -Force -ErrorAction Stop
        }
        $keyWasAbsent = ($Snap.PSObject.Properties['KeyExisted'] -and -not $Snap.KeyExisted) -or ($Snap -is [hashtable] -and $Snap.ContainsKey('KeyExisted') -and -not $Snap.KeyExisted)
        if ($keyWasAbsent) {
            $after = Get-Item -LiteralPath $Snap.Path -ErrorAction SilentlyContinue
            $hasVals = $after -and ($after.GetValueNames().Count -gt 0)
            $hasSubs = $after -and ($after.PSObject.Properties['SubKeyCount'] -and $after.SubKeyCount -gt 0)
            if ($after -and -not $hasVals -and -not $hasSubs) {
                Remove-Item -LiteralPath $Snap.Path -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Save-VdTweakState([string]$TweakName, $Spec) {
    if (-not $Spec) { return }
    if (-not (Test-Path $VdStateRoot)) { New-Item -Path $VdStateRoot -Force | Out-Null }
    # Keep the very first snapshot: re-applying must not overwrite the true original
    if ((Get-Item -Path $VdStateRoot).GetValueNames() -contains $TweakName) { return }
    $items = foreach ($e in $Spec) {
        if ($e.Reg) {
            @{ Type = 'Reg'; Snap = (Get-VdRegSnapshot $e.Reg $e.Name) }
        } elseif ($e.Svc) {
            $svcKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$($e.Svc)"
            $svc = Get-Service -Name $e.Svc -ErrorAction SilentlyContinue
            @{ Type = 'Svc'; Name = $e.Svc; WasRunning = [bool]($svc -and $svc.Status -eq 'Running')
               Start = (Get-VdRegSnapshot $svcKey 'Start'); Delayed = (Get-VdRegSnapshot $svcKey 'DelayedAutostart') }
        } elseif ($e.Key) {
            $subPath = "$($e.Key.TrimEnd('\'))\InprocServer32"
            @{ Type = 'Key'; Path = $e.Key; Existed = [bool](Test-Path -LiteralPath $e.Key); SubExisted = [bool](Test-Path -LiteralPath $subPath) }
        } elseif ($e.Hibernate) {
            $pKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Power'
            $h = (Get-ItemProperty -Path $pKey -Name HibernateEnabled -ErrorAction SilentlyContinue).HibernateEnabled
            if ($null -eq $h) {
                $h = (Get-ItemProperty -Path $pKey -Name HibernateEnabledDefault -ErrorAction SilentlyContinue).HibernateEnabledDefault
            }
            $hType = (Get-ItemProperty -Path $pKey -Name HiberFileType -ErrorAction SilentlyContinue).HiberFileType
            @{ Type = 'Hibernate'; Enabled = ($h -eq 1); HiberFileType = $hType }
        } elseif ($e.PowerPlan) {
            $m = [regex]::Match((powercfg /getactivescheme | Out-String), '[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}')
            if (-not $m.Success) { throw "Could not determine the active power plan GUID." }
            @{ Type = 'PowerPlan'; ActiveGuid = $m.Value }
        }
    }
    $json = ConvertTo-Json -InputObject @($items) -Depth 6 -Compress
    New-ItemProperty -Path $VdStateRoot -Name $TweakName -Value $json -PropertyType String -Force -ErrorAction Stop | Out-Null
}

function Restore-VdTweakState([string]$TweakName) {
    if (-not (Test-Path $VdStateRoot)) { return $false }
    $json = (Get-Item -Path $VdStateRoot).GetValue($TweakName)
    if (-not $json) { return $false }
    try {
        $parsed = $json | ConvertFrom-Json
    } catch {
        # Corrupted snapshot would otherwise lock Revert permanently; clear it and allow fallback Undo
        Remove-ItemProperty -Path $VdStateRoot -Name $TweakName -Force -ErrorAction SilentlyContinue
        return $false
    }
    foreach ($it in $parsed) {
        switch ($it.Type) {
            'Reg' { Restore-VdRegSnapshot $it.Snap }
            'Svc' {
                # Update Windows SCM directly via Set-Service so Start-Service does not fail with Error 1058
                $startVal = if ($it.Start -and $it.Start.Exists) { [int]$it.Start.Value } else { $null }
                $startupMap = @{ 2 = 'Automatic'; 3 = 'Manual'; 4 = 'Disabled' }
                if ($null -ne $startVal -and $startupMap.ContainsKey($startVal)) {
                    Set-Service -Name $it.Name -StartupType $startupMap[$startVal] -ErrorAction Stop
                } else {
                    Restore-VdRegSnapshot $it.Start
                }
                Restore-VdRegSnapshot $it.Delayed
                if ($it.WasRunning) { Start-Service -Name $it.Name -ErrorAction Stop }
            }
            'Key' {
                if (-not $it.Existed -and (Test-Path -LiteralPath $it.Path)) {
                    Remove-Item -LiteralPath $it.Path -Recurse -Force -ErrorAction Stop
                } elseif ($it.Existed -and $it.PSObject.Properties['SubExisted'] -and -not $it.SubExisted) {
                    $subPath = "$($it.Path.TrimEnd('\'))\InprocServer32"
                    if (Test-Path -LiteralPath $subPath) { Remove-Item -LiteralPath $subPath -Recurse -Force -ErrorAction Stop }
                }
            }
            'Hibernate' {
                if ($it.Enabled) {
                    powercfg /hibernate on | Out-Null
                    if ($it.PSObject.Properties['HiberFileType'] -and $it.HiberFileType -eq 0) {
                        powercfg /h /type reduced | Out-Null
                    }
                } else {
                    powercfg /hibernate off | Out-Null
                }
            }
            'PowerPlan' {
                if ($it.ActiveGuid) { powercfg /setactive $it.ActiveGuid | Out-Null }
                if ($it.ActiveGuid -ne $VdUltimatePlanGuid -and ((powercfg /list | Out-String) -match $VdUltimatePlanGuid)) {
                    powercfg /delete $VdUltimatePlanGuid 2>$null | Out-Null
                    $global:LASTEXITCODE = 0
                }
            }
        }
    }
    Remove-ItemProperty -Path $VdStateRoot -Name $TweakName -Force -ErrorAction SilentlyContinue
    return $true
}
