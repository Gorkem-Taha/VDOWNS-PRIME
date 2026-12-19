BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    . (Join-Path $SrcRoot 'lib/VdNative.ps1')
    $catalog = Get-Content (Join-Path $RepoRoot 'apps.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $ids = Get-VdCatalogIds $catalog
}

Describe 'apps.json catalog' {
    It 'has 7 categories and at least 90 curated apps' {
        @($catalog.PSObject.Properties).Count | Should -Be 7
        $ids.Count | Should -BeGreaterOrEqual 90
    }
    It 'has no duplicate ids' {
        @($ids | Group-Object | Where-Object Count -gt 1) | Should -BeNullOrEmpty
    }
    It 'every id passes Test-VdWingetPackageId validation' {
        $ids | Where-Object { -not (Test-VdWingetPackageId $_) } | Should -BeNullOrEmpty
    }
    It 'every entry has Name, Id, Desc, valid http(s) Url and optional valid Source' {
        foreach ($p in $catalog.PSObject.Properties) {
            foreach ($app in @($p.Value)) {
                $app.Name | Should -Not -BeNullOrEmpty
                $app.Desc | Should -Not -BeNullOrEmpty
                Test-VdHttpUrl $app.Url | Should -BeTrue
                if ($app.PSObject.Properties.Name -contains 'Source' -and $app.Source) {
                    $app.Source | Should -BeIn @('winget', 'msstore')
                }
            }
        }
    }
    It 'is embedded in the script as the offline fallback' {
        $embText = [regex]::Match((Get-VdScriptText), "(?s)\`$script:DefaultAppsJson = @'\r?\n(.*?)\r?\n'@").Groups[1].Value
        Get-VdCatalogIds ($embText | ConvertFrom-Json) | Should -Be $ids
    }
    It 'does not contain ids that were found invalid or EOL in winget' {
        $known = 'Signal.Signal', 'AnyDeskSoftwareGmbH.AnyDesk', 'Krita.Krita', 'ScottBrosius.Ditto', 'ImageGlass.ImageGlass',
                 'Python.Python.3', 'WhatsApp.WhatsApp', 'GamerSoftware.WallpaperEngine', 'mifi.LosslessCut', 'Razer.Synapse',
                 'Ryanoasis.NerdFonts.Meslo', 'RevoUninstaller.RevoUninstallerFree', 'Marticliment.UniGetUI',
                 'Microsoft.DotNet.DesktopRuntime.6', 'Microsoft.DotNet.DesktopRuntime.7'
        $ids | Where-Object { $_ -in $known } | Should -BeNullOrEmpty
    }
}
