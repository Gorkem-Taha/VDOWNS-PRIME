# Background task library (src/lib/Tasks.ps1) with a fake window/log and a fake winget.
# The fake Dispatcher runs the action inline, so the same code paths as in the app execute.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path $SrcRoot 'lib/VdNative.ps1')
    . (Join-Path $SrcRoot 'lib/TweakState.ps1')
    . (Join-Path $SrcRoot 'lib/Tasks.ps1')

    function New-FakeContext {
        $log = New-Object System.Text.StringBuilder
        $box = [pscustomobject]@{ Sb = $log }
        $box | Add-Member ScriptMethod AppendText { param($t) [void]$this.Sb.Append($t) }
        $box | Add-Member ScriptMethod ScrollToEnd { }
        $disp = [pscustomobject]@{}
        $disp | Add-Member ScriptMethod Invoke { param($a) $a.Invoke() }
        @{
            Window       = [pscustomobject]@{ Dispatcher = $disp }
            LogBox       = $box
            ProgressBar  = [pscustomobject]@{ Value = 0 }
            ProgressText = [pscustomobject]@{ Text = '' }
        }
    }
    function Get-FakeLog($SH) { $SH.LogBox.Sb.ToString() }
}

Describe 'UI helpers' {
    It 'Write-VdTaskLog formats and marshals a log line' {
        $SH = New-FakeContext
        Write-VdTaskLog $SH 'hello' 'WARN'
        Get-FakeLog $SH | Should -Match '^\[\d\d:\d\d:\d\d\] \[WARN\] hello\r\n$'
    }
    It 'is a no-op without a window (tests, unattended use)' {
        { Write-VdTaskLog $null 'x'; Set-VdTaskProgress @{} 'x' 5; Show-VdTaskMessage $null 'x' 'y' } | Should -Not -Throw
    }
    It 'Set-VdTaskProgress updates text and value' {
        $SH = New-FakeContext
        Set-VdTaskProgress $SH 'Installing' 40
        $SH.ProgressText.Text | Should -Be 'Installing'
        $SH.ProgressBar.Value | Should -Be 40
    }
}

Describe 'Invoke-VdWingetBatch' {
    BeforeAll {
        # Fake winget: exit code chosen per package id
        function Invoke-VdNative { param($File, $ArgList, $Encoding)
            $script:Calls += , @($ArgList)
            $code = switch ($ArgList[2]) {
                'Ok.App'        { 0 }
                'Already.App'   { -1978335135 }
                'UpToDate.App'  { -1978335189 }
                'Reboot.App'    { 3010 }
                'Missing.App'   { -1978335212 }
                default         { 1 }
            }
            $err = if ($code -eq 1) { 'Installer hash does not match' } else { '' }
            [pscustomobject]@{ ExitCode = $code; Output = ''; Error = $err }
        }
    }
    BeforeEach { $script:Calls = @() }

    It 'reports success, reboot-required, already-installed and failure with error detail' {
        $SH = New-FakeContext
        $apps = @(
            @{ Id = 'Ok.App'; Name = 'Ok' },
            @{ Id = 'Already.App'; Name = 'Already' },
            @{ Id = 'Reboot.App'; Name = 'Reboot' },
            @{ Id = 'Bad.App'; Name = 'Bad' }
        )
        Invoke-VdWingetBatch -Apps $apps -Action install -SH $SH
        $log = Get-FakeLog $SH
        $log | Should -Match '\[SUCCESS\] Installed: Ok'
        $log | Should -Match '\[INFO\] Already installed: Already'
        $log | Should -Match '\[WARN\] Installed \(reboot required\): Reboot'
        $log | Should -Match '\[ERROR\] Failed to install Bad \(winget exit code 1\) - Installer hash does not match'
        $log | Should -Match '2 succeeded, 1 failed, 1 skipped'
        $SH.ProgressBar.Value | Should -Be 100
    }
    It 'installs with exact ids, passes Source when provided, and never --force' {
        Invoke-VdWingetBatch -Apps @(@{ Id = '9NKSQGP7F2NH'; Name = 'WhatsApp'; Source = 'msstore' }) -Action install -SH $null
        $Calls[0] | Should -Contain '-e'
        $Calls[0] | Should -Contain '--source'
        $Calls[0] | Should -Contain 'msstore'
        $Calls[0] | Should -Not -Contain '--force'
    }
    It 'uninstall treats not-found as skipped and already-installed as a failure' {
        $SH = New-FakeContext
        Invoke-VdWingetBatch -Apps @(@{ Id = 'Missing.App'; Name = 'Missing' }, @{ Id = 'Already.App'; Name = 'Already' }) -Action uninstall -SH $SH
        $log = Get-FakeLog $SH
        $log | Should -Match '\[INFO\] Not installed \(skipped\): Missing'
        $log | Should -Match '\[ERROR\] Failed to uninstall Already'
    }
}

Describe 'Invoke-VdTweakBatch' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'RegistryFake.ps1')
        function Stop-Process { }   # no Explorer restart in tests
        function Start-Sleep { }
        function Get-Process { [pscustomobject]@{ Name = 'explorer' } }
        Reset-VdFakeSystem
        New-Item 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
        New-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -Name HideFileExt -Value 1 -PropertyType DWord
        foreach ($v in 'essentialTweaks', 'uiTweaks', 'perfTweaks') { . ([scriptblock]::Create((Get-VdAssignmentText $v))) }
        $t = ($uiTweaks | Where-Object Name -eq 'Show File Extensions')
        $script:ApplyItem = @{ Name = $t.Name; ScriptStr = $t.Do.ToString(); State = $t.State; NeedsExplorerRestart = $t.NeedsExplorerRestart }
        $script:RevertItem = @{ Name = $t.Name; ScriptStr = $t.Undo.ToString(); State = $t.State; NeedsExplorerRestart = $t.NeedsExplorerRestart }
    }

    It 'applies with a snapshot, then reverts to the exact original' {
        $SH = New-FakeContext
        Invoke-VdTweakBatch -Tweaks @($ApplyItem) -Mode Apply -SH $SH | Should -Be 1
        $Reg[(Norm 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced')]['HideFileExt'].Value | Should -Be 0
        Invoke-VdTweakBatch -Tweaks @($RevertItem) -Mode Revert -SH $SH | Should -Be 1
        $Reg[(Norm 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced')]['HideFileExt'].Value | Should -Be 1
        Get-FakeLog $SH | Should -Match 'Reverted: Show File Extensions - original state restored'
    }
    It 'reports a failing tweak as an error, not as success' {
        $SH = New-FakeContext
        $bad = @{ Name = 'Broken'; ScriptStr = 'throw "boom"'; State = $null }
        Invoke-VdTweakBatch -Tweaks @($bad) -Mode Apply -SH $SH | Should -Be 0
        $log = Get-FakeLog $SH
        $log | Should -Match '\[ERROR\] Failed to apply: Broken - boom'
        $log | Should -Not -Match 'SUCCESS'
    }
    It 'treats a non-zero native exit code as failure' {
        $SH = New-FakeContext
        $bad = @{ Name = 'NativeFail'; ScriptStr = '$global:LASTEXITCODE = 5'; State = $null }
        Invoke-VdTweakBatch -Tweaks @($bad) -Mode Apply -SH $SH | Should -Be 0
        Get-FakeLog $SH | Should -Match 'exited with code 5'
    }
}

Describe 'Clear-VdTempDirectory' {
    It 'refuses empty, relative or root paths' {
        { Clear-VdTempDirectory -TempPath '' } | Should -Throw '*empty*'
        { Clear-VdTempDirectory -TempPath 'relative/tmp' } | Should -Throw '*not rooted*'
        { Clear-VdTempDirectory -TempPath $(if ($OnWindows) { 'C:\' } else { '/' }) } | Should -Throw '*root*'
    }

    It 'removes regular files while preserving VDOWNS_* folders' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("vd_test_clean_" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        try {
            Set-Content -Path (Join-Path $tmp 'junk.txt') -Value 'x'
            $keepDir = Join-Path $tmp 'VDOWNS_KeepMe'
            New-Item -ItemType Directory -Path $keepDir -Force | Out-Null
            Set-Content -Path (Join-Path $keepDir 'safe.txt') -Value 'ok'
            $res = Clear-VdTempDirectory -TempPath $tmp
            $res.Removed | Should -Be 1
            $res.Skipped | Should -Be 1
            Test-Path (Join-Path $tmp 'junk.txt') | Should -BeFalse
            Test-Path (Join-Path $keepDir 'safe.txt') | Should -BeTrue
        } finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Invoke-VdConfigRestore security' {
    It 'aborts on zip-slip traversal entry' {
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $zipPath = Join-Path ([System.IO.Path]::GetTempPath()) ("vd_slip_" + [guid]::NewGuid().ToString('N') + '.zip')
        try {
            $fs = [System.IO.File]::Create($zipPath)
            $arch = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create)
            $entry = $arch.CreateEntry('../escaped.txt')
            $sw = New-Object System.IO.StreamWriter($entry.Open())
            $sw.Write('evil')
            $sw.Dispose(); $arch.Dispose(); $fs.Dispose()

            $SH = New-FakeContext
            Invoke-VdConfigRestore -SrcZip $zipPath -SH $SH
            Get-FakeLog $SH | Should -Match 'Unsafe path in archive'
            Get-FakeLog $SH | Should -Not -Match 'completed successfully'
        } finally {
            Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
        }
    }

    It 'aborts when archive exceeds MaxEntries (zip-bomb guard)' {
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $zipPath = Join-Path ([System.IO.Path]::GetTempPath()) ("vd_bomb_" + [guid]::NewGuid().ToString('N') + '.zip')
        try {
            $fs = [System.IO.File]::Create($zipPath)
            $arch = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create)
            for ($i = 1; $i -le 5; $i++) {
                $e = $arch.CreateEntry("file$i.txt")
                $sw = New-Object System.IO.StreamWriter($e.Open()); $sw.Write('a'); $sw.Dispose()
            }
            $arch.Dispose(); $fs.Dispose()

            $SH = New-FakeContext
            Invoke-VdConfigRestore -SrcZip $zipPath -SH $SH -MaxEntries 3
            Get-FakeLog $SH | Should -Match 'too many entries'
        } finally {
            Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Invoke-VdStream' {
    It 'streams stdout, drops progress spinners and reports the exit code' {
        $SH = New-FakeContext
        if ($OnWindows) {
            Invoke-VdStream -FileName 'powershell.exe' -ArgList @('-NoProfile', '-Command', "'line1'; '-'; 'line2'; exit 4") -SH $SH | Should -Be 4
        } else {
            Invoke-VdStream -FileName '/bin/sh' -ArgList @('-c', "echo line1; echo '-'; echo line2; exit 4") -SH $SH | Should -Be 4
        }
        $log = Get-FakeLog $SH
        $log | Should -Match 'line1\r\nline2\r\n'
        $log | Should -Match 'FINISHED WITH ERRORS \(exit code 4\)'
    }
}
