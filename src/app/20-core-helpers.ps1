# =============================================================================
# 5. DATA STORES AND HELPER FUNCTIONS
# =============================================================================
$script:DefaultAppsJson = @'
#@include ../apps.json
'@

$script:InstallList  = [System.Collections.ArrayList]::new()
$script:TweakList    = [System.Collections.ArrayList]::new()
$script:FeatureList  = [System.Collections.ArrayList]::new()
$script:DebloatList  = [System.Collections.ArrayList]::new()
$script:WingetList   = [System.Collections.ArrayList]::new()
$script:ActiveTasks  = [System.Collections.ArrayList]::new()
$script:LogLineCount = 0
$script:LogErrorCount = 0
$script:MaxLogChars  = 200000

function Update-LogBadge {
    if (-not $lblLogCount) { return }
    if ($script:LogErrorCount -gt 0) {
        $lblLogCount.Text = "$($script:LogLineCount) LINES | $($script:LogErrorCount) ERR"
        $lblLogCount.Foreground = Get-VdBrush "#F85149"
    } elseif ($script:LogLineCount -gt 0) {
        $lblLogCount.Text = "$($script:LogLineCount) LINES"
        $lblLogCount.Foreground = Get-VdBrush "#58A6FF"
    } else {
        $lblLogCount.Text = "READY"
        $lblLogCount.Foreground = Get-VdBrush "#58A6FF"
    }
}

function Expand-AppLogDrawer {
    if ($logPanelGrid -and $logBox -and -not $script:logExpanded) {
        $logPanelGrid.Height = 160
        $logBox.Visibility = "Visible"
        if ($btnToggleLog) { $btnToggleLog.Content = "▼ Collapse" }
        $script:logExpanded = $true
    }
}

function Write-AppLog {
    param([string]$Text, [string]$Type = "INFO")
    if (-not $logBox) { return }
    $timestamp = Get-Date -Format 'HH:mm:ss'
    $logBox.AppendText("[$timestamp] [$Type] $Text`r`n")
    if ($logBox.Text.Length -gt $script:MaxLogChars) {
        $logBox.Text = $logBox.Text.Substring($logBox.Text.Length - [int]($script:MaxLogChars * 0.75))
    }
    $logBox.ScrollToEnd()
    $script:LogLineCount++
    if ($Type -eq "ERROR") { $script:LogErrorCount++ }
    Update-LogBadge
}

function Switch-AppTab {
    param([string]$TabName)
    $vCur = Get-UIElement "viewCurated"; $vWin = Get-UIElement "viewWinget"
    $bCur = Get-UIElement "btnTabCurated"; $bWin = Get-UIElement "btnTabWinget"
    if ($TabName -eq "winget") {
        if ($vCur) { $vCur.Visibility = "Collapsed" }
        if ($vWin) { $vWin.Visibility = "Visible" }
        if ($bCur) { $bCur.Tag = $null }
        if ($bWin) { $bWin.Tag = "Active" }
    } else {
        if ($vCur) { $vCur.Visibility = "Visible" }
        if ($vWin) { $vWin.Visibility = "Collapsed" }
        if ($bCur) { $bCur.Tag = "Active" }
        if ($bWin) { $bWin.Tag = $null }
    }
}

function Show-Page {
    param([string]$PageName)
    $pInst = Get-UIElement "pageInstall"; if ($pInst) { $pInst.Visibility = "Collapsed" }
    $pTwk  = Get-UIElement "pageTweaks";  if ($pTwk)  { $pTwk.Visibility  = "Collapsed" }
    $pCfg  = Get-UIElement "pageConfig";  if ($pCfg)  { $pCfg.Visibility  = "Collapsed" }
    $pDeb  = Get-UIElement "pageDebloat"; if ($pDeb)  { $pDeb.Visibility  = "Collapsed" }
    $pUpd  = Get-UIElement "pageUpdates"; if ($pUpd)  { $pUpd.Visibility  = "Collapsed" }
    $pBak  = Get-UIElement "pageBackup";  if ($pBak)  { $pBak.Visibility  = "Collapsed" }

    $bInst = Get-UIElement "btnMenuInstall"; if ($bInst) { $bInst.Tag = $null }
    $bTwk  = Get-UIElement "btnMenuTweaks";  if ($bTwk)  { $bTwk.Tag  = $null }
    $bCfg  = Get-UIElement "btnMenuConfig";  if ($bCfg)  { $bCfg.Tag  = $null }
    $bDeb  = Get-UIElement "btnMenuDebloat"; if ($bDeb)  { $bDeb.Tag  = $null }
    $bUpd  = Get-UIElement "btnMenuUpdates"; if ($bUpd)  { $bUpd.Tag  = $null }
    $bBak  = Get-UIElement "btnMenuBackup";  if ($bBak)  { $bBak.Tag  = $null }

    switch ($PageName) {
        "install" {
            if ($pInst) { $pInst.Visibility = "Visible" }
            if ($bInst) { $bInst.Tag = "Active" }
            Switch-AppTab "curated"
        }
        "winget"  {
            if ($pInst) { $pInst.Visibility = "Visible" }
            if ($bInst) { $bInst.Tag = "Active" }
            Switch-AppTab "winget"
        }
        "tweaks"  { if ($pTwk)  { $pTwk.Visibility  = "Visible" }; if ($bTwk)  { $bTwk.Tag  = "Active" } }
        "config"  { if ($pCfg)  { $pCfg.Visibility  = "Visible" }; if ($bCfg)  { $bCfg.Tag  = "Active" } }
        "debloat" { if ($pDeb)  { $pDeb.Visibility  = "Visible" }; if ($bDeb)  { $bDeb.Tag  = "Active" } }
        "updates" { if ($pUpd)  { $pUpd.Visibility  = "Visible" }; if ($bUpd)  { $bUpd.Tag  = "Active" } }
        "backup"  { if ($pBak)  { $pBak.Visibility  = "Visible" }; if ($bBak)  { $bBak.Tag  = "Active" } }
    }
}

function Test-WingetAvailable {
    $cmd = Get-Command winget -ErrorAction SilentlyContinue
    if ($cmd) { return $true }
    $appInst = Get-ChildItem -Path "$env:ProgramFiles\WindowsApps\Microsoft.DesktopAppInstaller_*_x64__8wekyb3d8bbwe\winget.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($appInst) { return $true }
    [System.Windows.MessageBox]::Show(
        "Winget (Windows Package Manager) is not installed or not accessible in this account.`nInstall 'App Installer' from the Microsoft Store or github.com/microsoft/winget-cli/releases.",
        "Winget Not Found", "OK", "Warning")
    return $false
}

# Hidden native-process runner shared by the UI thread and every background runspace.
$script:VdNativeLib = @'
#@include lib/VdNative.ps1
'@
. ([scriptblock]::Create($script:VdNativeLib))

# Tweak state library loaded early so any background task can snapshot/restore immediately.
$script:TweakStateLib = @'
#@include lib/TweakState.ps1
'@

# Background task library (src/lib/Tasks.ps1), loaded into every task runspace.
$script:VdTasksLib = @'
#@include lib/Tasks.ps1
'@

# Completion watcher for background runspaces. Deliberately no closure: the tick handler and
# OnComplete run in the script's scope, so script functions (Write-AppLog, Get-UIElement, ...)
# resolve both in the compiled .exe and when the .ps1 is started with -File.
function Watch-Runspace {
    param($PS, $Handle, $Runspace, [scriptblock]$OnComplete, [string]$Label = 'Task')
    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(400)
    $entry = @{ Timer = $t; PS = $PS; Handle = $Handle; Runspace = $Runspace; OnComplete = $OnComplete; Label = $Label }
    $t.Tag = $entry
    [void]$script:ActiveTasks.Add($entry)
    $t.Add_Tick({
        $st = $this.Tag
        if (-not $st.Handle.IsCompleted) { return }
        $this.Stop()
        [void]$script:ActiveTasks.Remove($st)
        $result = $null
        try {
            try { $result = $st.PS.EndInvoke($st.Handle) } catch { Write-AppLog "Background task failed: $($_.Exception.Message)" "ERROR" }
            foreach ($e in @($st.PS.Streams.Error)) { Write-AppLog "Background task error: $($e.Exception.Message)" "ERROR" }
        } finally {
            try { $st.PS.Dispose() } catch { Write-Verbose "PS dispose skipped." }
            try { $st.Runspace.Close() } catch { Write-Verbose "Runspace close skipped." }
            try { $st.Runspace.Dispose() } catch { Write-Verbose "Runspace dispose skipped." }
        }
        if ($st.OnComplete) {
            try { & $st.OnComplete $result } catch { Write-AppLog "Completion handler failed: $($_.Exception.Message)" "ERROR" }
        }
    })
    $t.Start()
}

# Context handed to a task: the window (for its Dispatcher) and the controls it may update.
function New-VdTaskContext {
    param($ProgressBar, $ProgressText)
    [hashtable]::Synchronized(@{ Window = $window; LogBox = $logBox; ProgressBar = $ProgressBar; ProgressText = $ProgressText })
}

# Runs one function from the task library in a fresh runspace; OnComplete gets its output on
# the UI thread (see Watch-Runspace). The only place that creates runspaces.
function Start-VdTask {
    param([string]$Command, [hashtable]$Parameters = @{}, [scriptblock]$OnComplete)
    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    [void]$ps.AddScript((@($script:VdNativeLib, $script:TweakStateLib, $script:VdTasksLib) -join "`n"))
    [void]$ps.AddStatement().AddCommand($Command)
    foreach ($k in $Parameters.Keys) { [void]$ps.AddParameter($k, $Parameters[$k]) }
    $handle = $ps.BeginInvoke()
    Watch-Runspace -PS $ps -Handle $handle -Runspace $runspace -OnComplete $OnComplete -Label $Command
}

function Start-StreamingCommand {
    param(
        [string]$FileName,
        [string]$Arguments = '',
        [string[]]$ArgList = @(),
        [scriptblock]$OnComplete
    )
    Expand-AppLogDrawer
    $displayArgs = if ($ArgList -and $ArgList.Count -gt 0) { Format-VdNativeArgList $ArgList } else { $Arguments }
    $shown = if ($FileName -eq "powershell.exe" -and $displayArgs -match '-EncodedCommand') { "powershell.exe (script)" } else { "$FileName $displayArgs" }
    Write-AppLog $shown "CMD"
    $taskParams = @{ FileName = $FileName; Arguments = $Arguments; ArgList = $ArgList; SH = (New-VdTaskContext) }
    Start-VdTask 'Invoke-VdStream' $taskParams -OnComplete $OnComplete
}

function Start-PSStreamingCommand {
    param([string]$PSScript, [scriptblock]$OnComplete)
    $bytes = [System.Text.Encoding]::Unicode.GetBytes($PSScript)
    $encoded = [Convert]::ToBase64String($bytes)
    Start-StreamingCommand -FileName "powershell.exe" -ArgList @('-NonInteractive', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded) -OnComplete $OnComplete
}
