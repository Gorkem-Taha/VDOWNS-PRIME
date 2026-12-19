BeforeDiscovery {
    $IsWin = ($env:OS -eq 'Windows_NT')   # -Skip values are evaluated during discovery
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path $SrcRoot 'lib/VdNative.ps1')
}

Describe 'ConvertFrom-VdWingetTable' {
    It 'handles CRLF output (real winget on Windows)' {
        $crlf = "Name     Id             Version  Source`r`n---------------------------------------`r`nFirefox  Mozilla.Firefox  133.0  winget`r`n"
        $r = @(ConvertFrom-VdWingetTable $crlf)
        $r.Count | Should -Be 1
        $r[0].Id | Should -Be 'Mozilla.Firefox'
        $r[0].Version | Should -Be '133.0'
        $r[0].Source | Should -Be 'winget'
    }

    It 'parses winget list by column offsets, ignoring progress noise and the summary' {
        $ell = [char]0x2026
        $list = "   - `r   \ `r" + @"
Name                                   Id                                Version        Available     Source
-----------------------------------------------------------------------------------------------------------
7-Zip 24.08 (x64)                      7zip.7zip                         24.08          24.09         winget
Microsoft Visual Studio Code (User)    Microsoft.VisualStudioCode        1.95.3                       winget
Some Very Long Application Name That$ell  Vendor.LongApp                    1.0.0.12345                  winget
Old Tool                               ARP\Machine\X64\{AB12-CD34}       1.2
Notepad++ (64-bit x64)                 Notepad++.Notepad++               8.7.1          8.7.4         winget

2 upgrades available.
"@
        $r = @(ConvertFrom-VdWingetTable $list)
        $r.Count | Should -Be 5
        $r[0].Id | Should -Be '7zip.7zip'
        $r[0].Version | Should -Be '24.08'
        $r[0].Source | Should -Be 'winget'
        $r[2].Name | Should -Be "Some Very Long Application Name That$ell"
        $r[2].Id | Should -Be 'Vendor.LongApp'
        $r[3].Id | Should -Be 'ARP\Machine\X64\{AB12-CD34}'
        $r[3].Source | Should -Be ''
        $r[4].Id | Should -Be 'Notepad++.Notepad++'
    }

    It 'parses winget search with a Match column (Source is the last column)' {
        $search = @'
Name                      Id                          Version  Match             Source
-----------------------------------------------------------------------------------------
Visual Studio Code        Microsoft.VisualStudioCode  1.95.3   Moniker: vscode   winget
VSCodium                  VSCodium.VSCodium           1.95.3.2 Tag: vscode       winget
'@
        $r = @(ConvertFrom-VdWingetTable $search)
        $r.Count | Should -Be 2
        $r[0].Id | Should -Be 'Microsoft.VisualStudioCode'
        $r[1].Version | Should -Be '1.95.3.2'
        $r[1].Source | Should -Be 'winget'
    }

    It 'handles localized Turkish headers without mojibake across every column' {
        $u = [char]0x00FC
        $tr = @"
Ad                Kimlik             S${u}r${u}m    Kaynak
-----------------------------------------------------
Mozilla Firefox   Mozilla.Firefox    133.0    winget
"@
        $r = @(ConvertFrom-VdWingetTable $tr)
        $r.Count | Should -Be 1
        $r[0].Name | Should -Be 'Mozilla Firefox'
        $r[0].Id | Should -Be 'Mozilla.Firefox'
        $r[0].Version | Should -Be '133.0'
        $r[0].Source | Should -Be 'winget'
    }

    It 'handles multi-word localized headers and trailing bare CR' {
        $multi = "Name              Id                Version    Available Version  Source`r`n------------------------------------------------------------------------`r`nFirefox           Mozilla.Firefox   133.0      134.0              winget`r`r`n"
        $r = @(ConvertFrom-VdWingetTable $multi)
        $r.Count | Should -Be 1
        $r[0].Id | Should -Be 'Mozilla.Firefox'
        $r[0].Version | Should -Be '133.0'
        $r[0].Source | Should -Be 'winget'
    }

    It 'does not treat a 4-column Available version as Source' {
        $four = "Name              Id                Version    Available`r`n--------------------------------------------------------`r`n7-Zip             7zip.7zip         24.08      24.09`r`n"
        $r = @(ConvertFrom-VdWingetTable $four)
        $r.Count | Should -Be 1
        $r[0].Version | Should -Be '24.08'
        $r[0].Source | Should -Be ''
    }

    It 'returns nothing when there is no table' {
        @(ConvertFrom-VdWingetTable 'No installed package found matching input criteria.').Count | Should -Be 0
    }
}

Describe 'Argument quoting and validators' {
    It 'escapes backslashes before quotes and at end of quoted arguments (CommandLineToArgvW)' {
        Format-VdNativeArg '' | Should -Be '""'
        Format-VdNativeArg 'simple' | Should -Be 'simple'
        Format-VdNativeArg 'C:\My Folder\' | Should -Be '"C:\My Folder\\"'
        Format-VdNativeArg 'foo\" --source evil' | Should -Be '"foo\\\" --source evil"'
    }

    It 'validates winget package ids and rejects flag injection' {
        Test-VdWingetPackageId 'Mozilla.Firefox' | Should -BeTrue
        Test-VdWingetPackageId 'Notepad++.Notepad++' | Should -BeTrue
        Test-VdWingetPackageId 'Microsoft.VCRedist.2015+.x64' | Should -BeTrue
        Test-VdWingetPackageId '9NKSQGP7F2NH' | Should -BeTrue
        Test-VdWingetPackageId '--override' | Should -BeFalse
        Test-VdWingetPackageId 'foo\" --source evil' | Should -BeFalse
        Test-VdWingetPackageId '' | Should -BeFalse
    }

    It 'validates http(s) URLs strictly' {
        Test-VdHttpUrl 'https://github.com/Devolutions/UniGetUI' | Should -BeTrue
        Test-VdHttpUrl 'http://example.com/path' | Should -BeTrue
        Test-VdHttpUrl 'http://' | Should -BeFalse
        Test-VdHttpUrl 'file:///C:/Windows/calc.exe' | Should -BeFalse
        Test-VdHttpUrl 'javascript:alert(1)' | Should -BeFalse
    }
}

Describe 'Invoke-VdNative' {
    BeforeAll {
        if ($OnWindows) {
            $shell = 'cmd.exe'
            $mk = { param($cmd) @('/d', '/c', $cmd) }
        } else {
            $shell = '/bin/sh'
            $mk = { param($cmd) @('-c', $cmd) }
        }
    }

    It 'returns exit code, stdout and stderr' {
        $cmd = if ($OnWindows) { 'echo out& echo err 1>&2& exit /b 3' } else { 'echo out; echo err 1>&2; exit 3' }
        $r = Invoke-VdNative $shell (& $mk $cmd) 'UTF8'
        $r.ExitCode | Should -Be 3
        $r.Output.Trim() | Should -Be 'out'
        $r.Error.Trim() | Should -Be 'err'
    }

    It 'does not deadlock when a tool floods stderr' {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $r = if ($OnWindows) {
            Invoke-VdNative 'powershell.exe' @('-NoProfile', '-Command', "[Console]::Error.Write(('e' * 262144)); 'done'") 'UTF8'
        } else {
            Invoke-VdNative $shell (& $mk 'head -c 262144 /dev/zero | tr "\0" e 1>&2; echo done') 'UTF8'
        }
        $r.Output.Trim() | Should -Be 'done'
        $r.Error.Length | Should -BeGreaterOrEqual 262144
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 60
    }

    It 'quotes arguments with spaces, quotes, backslashes and empty strings' {
        if ($OnWindows) {
            $tmpPs = Join-Path ([System.IO.Path]::GetTempPath()) ("vd_arg_" + [guid]::NewGuid().ToString('N') + '.ps1')
            Set-Content -Path $tmpPs -Value 'param($a,$b,$c); "$a|$b|$c"' -Encoding ASCII
            try {
                $r = Invoke-VdNative 'powershell.exe' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $tmpPs, 'a b', 'C:\My Folder\', 'say "hi"') 'UTF8'
                $r.ExitCode | Should -Be 0
                $r.Output.Trim() | Should -Be 'a b|C:\My Folder\|say "hi"'
            } finally {
                Remove-Item -LiteralPath $tmpPs -Force -ErrorAction SilentlyContinue
            }
        } else {
            $r = Invoke-VdNative '/usr/bin/printf' @('%s|', 'a b', 'say "hi"', '') 'UTF8'
            $r.Output | Should -Be 'a b|say "hi"||'
        }
    }
}
