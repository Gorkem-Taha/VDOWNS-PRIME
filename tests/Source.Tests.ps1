BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $text = Get-VdScriptText
}

Describe 'Generated script' {
    It 'is in sync with src/ (run tools/Merge-Source.ps1 after editing src/)' {
        { & (Join-Path $RepoRoot 'tools/Merge-Source.ps1') -Check } | Should -Not -Throw
    }

    It 'is saved as UTF-8 with BOM (Windows PowerShell 5.1)' {
        $b = [System.IO.File]::ReadAllBytes($ScriptPath)
        ($b[0], $b[1], $b[2]) -join ',' | Should -Be '239,187,191'
    }

    It 'parses: <_>' -ForEach @('VDOWNS_PRIME.ps1', 'build.ps1', 'vdowns.ps1', 'tools/Merge-Source.ps1', 'tools/Invoke-Lint.ps1') {
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot $_), [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }

    It 'every src/lib file parses on its own and stays ASCII-only: <_>' -ForEach @(Get-ChildItem (Join-Path (Split-Path $PSScriptRoot -Parent) 'src/lib') -Filter *.ps1 | ForEach-Object Name) {
        $libPath = Join-Path $SrcRoot "lib/$_"
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($libPath, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $bytes = [System.IO.File]::ReadAllBytes($libPath)
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}

Describe 'XAML' {
    It 'is well-formed with unique element names' {
        $names = Get-VdXamlNames -ExcludeTemplates
        @($names | Group-Object | Where-Object Count -gt 1) | Should -BeNullOrEmpty
        $names.Count | Should -BeGreaterThan 80
    }

    It 'has no named element the script never uses' {
        $unused = Get-VdXamlNames -ExcludeTemplates |
            Where-Object { ([regex]::Matches($text, "\b$_\b")).Count -le 1 }
        $unused | Should -BeNullOrEmpty
    }

    It 'has no script handler for a button that does not exist' {
        $names = Get-VdXamlNames
        $handled = [regex]::Matches($text, '(?m)^\s*(?:if \()?\$(btn\w+)(?:\)|\.Add_Click)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
        $handled.Count | Should -BeGreaterThan 30
        $codeCreated = [regex]::Matches($text, '\$(btn\w+) = New-Object') | ForEach-Object { $_.Groups[1].Value }
        $handled | Where-Object { $_ -notin $names -and $_ -notin $codeCreated } | Should -BeNullOrEmpty
    }
}

Describe 'Code rules' {
    It 'never uses GetNewClosure (closures lose script functions under -File)' {
        $text | Should -Not -Match 'GetNewClosure'
    }
    It 'runs console tools only through Invoke-VdNative (no window flashes)' {
        $text | Should -Not -Match '& winget|& code|\breg (add|delete)\b'
    }
    It 'never forces a winget reinstall' {
        $text | Should -Not -Match "(?<!un)install --id[^\r\n]*--force"
        $text | Should -Not -Match "(?<!un)'install',[^\r\n]*'--force'"
    }
    It 'tweaks run with ErrorAction Stop' {
        Get-Content (Join-Path $SrcRoot 'lib/Tasks.ps1') -Raw | Should -Match "function Invoke-VdTweakBatch \{[^}]*\`$ErrorActionPreference = 'Stop'"
    }
    It 'creates runspaces in exactly one place (Start-VdTask)' {
        ([regex]::Matches($text, 'runspacefactory\]::CreateRunspace')).Count | Should -Be 1
    }
    It 'keeps controls in script scope only (no globals)' {
        ($text -replace '\$global:LASTEXITCODE', '') | Should -Not -Match '\$global:'
    }
    It 'has no -SkipPublisherCheck in the app' {
        $text | Should -Not -Match 'SkipPublisherCheck'
    }
    It 'verifies OO ShutUp10 and PSWindowsUpdate signatures (incl. .ps1xml)' {
        $text | Should -Match 'Get-AuthenticodeSignature -FilePath \$exe'
        $text | Should -Match '\[version\]"2\.2\.1\.5"'
        $text | Should -Match 'SignerCertificate\.Subject -notmatch "Michal Gajda"'
        $text | Should -Match '\.ps1xml'
    }
    It 'enforces allow-list validation on Startup Manager restore paths' {
        $text | Should -Match 'StartupAllowedPaths -notcontains \$dest'
    }
    It 'never runs bare Remove-Item on $env:TEMP\*' {
        $text | Should -Not -Match 'Remove-Item\s+"\$env:TEMP\\\*"'
    }
    It 'Disk Cleanup allow-list never includes user or recovery data' {
        $block = [regex]::Match($text, '(?s)\$safeHandlers = @\((.*?)\)').Groups[1].Value
        $block | Should -Not -BeNullOrEmpty
        $block | Should -Not -Match 'DownloadsFolder|Recycle Bin|Previous Installations|Windows ESD|Language Pack'
    }
    It 'restore guards against zip-slip' {
        $text | Should -Not -Match 'Expand-Archive -Path \$srcZip'
        $text | Should -Match 'Unsafe path in archive'
    }
    It 'web links and wizard URLs use strict Test-VdHttpUrl validation' {
        ([regex]::Matches($text, '\bTest-VdHttpUrl\b')).Count | Should -BeGreaterOrEqual 3
    }
}

Describe 'Version and release plumbing' {
    BeforeAll {
        $version = [regex]::Match($text, '(?m)^\$script:VdownsVersion = "(\d+\.\d+\.\d+)"').Groups[1].Value
    }
    It 'defines the version once' {
        $version | Should -Match '^\d+\.\d+\.\d+$'
        ($text -replace '(?m)^\s*#.*$', '') | Should -Not -Match 'v\d+\.\d+\.\d+'
    }
    It 'CHANGELOG has a dated entry for the version' {
        Get-Content (Join-Path $RepoRoot 'CHANGELOG.md') -Raw | Should -Match "(?m)^## \[$([regex]::Escape($version))\] - \d{4}-\d{2}-\d{2}\r?$"
    }
    It 'README badge shows the version' {
        Get-Content (Join-Path $RepoRoot 'README.md') -Raw | Should -Match "Version-v$([regex]::Escape($version))-"
    }
    It 'LICENSE starts cleanly with MIT License (no markdown fence)' {
        (Get-Content (Join-Path $RepoRoot 'LICENSE') -TotalCount 1) | Should -Be 'MIT License'
    }
    It 'pins every GitHub Action to a commit SHA: <_>' -ForEach @(Get-ChildItem (Join-Path (Split-Path $PSScriptRoot -Parent) '.github/workflows') -Filter *.yml | ForEach-Object Name) {
        $wf = Get-Content (Join-Path $RepoRoot ".github/workflows/$_") -Raw
        $uses = [regex]::Matches($wf, '(?m)^\s*(?:-\s*)?uses:\s*(\S+)') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -notmatch '^\./' }
        $uses | Where-Object { $_ -notmatch '@[0-9a-f]{40}$' } | Should -BeNullOrEmpty
    }
    It 'pins ps2exe' {
        Get-Content (Join-Path $RepoRoot 'build.ps1') -Raw | Should -Match '\$ps2exeVersion = "\d+\.\d+\.\d+"'
    }
    It 'does not commit build outputs or duplicate sources' {
        Test-Path (Join-Path $RepoRoot 'VDOWNS_PRIME.exe') | Should -BeFalse
        Test-Path (Join-Path $RepoRoot 'Source') | Should -BeFalse
    }
}
