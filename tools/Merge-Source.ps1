<#
.SYNOPSIS
    Builds VDOWNS_PRIME.ps1 from the files under src/.
.DESCRIPTION
    VDOWNS_PRIME.ps1 stays a single file because ps2exe compiles one script and users run it
    directly. The source of truth lives in src/:

      src/app/NN-*.ps1   fragments of the one script scope, concatenated in file-name order
      src/lib/*.ps1      self-contained helper libraries (loaded into runspaces, unit-tested)
      src/ui/*.xaml      WPF markup
      apps.json          catalog, embedded as the offline fallback

    A line consisting only of  #@include <path>  (path relative to src/, or ../ for the repo
    root) is replaced by that file's content. Includes always sit inside a here-string in the
    fragment, so the included file is pasted verbatim.

    Run without arguments to regenerate VDOWNS_PRIME.ps1 (UTF-8 with BOM, LF line endings).
    -Check fails if the committed VDOWNS_PRIME.ps1 is not what src/ produces (used by CI/build).
#>
[CmdletBinding()]
param([switch]$Check)

$ErrorActionPreference = 'Stop'
$root   = Split-Path $PSScriptRoot -Parent
$srcDir = Join-Path $root 'src'
$target = Join-Path $root 'VDOWNS_PRIME.ps1'
$utf8   = New-Object System.Text.UTF8Encoding($false)

function Read-Normalized([string]$Path) {
    $t = [System.IO.File]::ReadAllText($Path, $utf8)
    if ($t.Length -gt 0 -and $t[0] -eq [char]0xFEFF) { $t = $t.Substring(1) }
    $t = $t -replace "`r`n", "`n"
    if ($t.EndsWith("`n")) { $t = $t.Substring(0, $t.Length - 1) }
    return $t
}

$rootFull = [System.IO.Path]::GetFullPath($root).TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
$appFiles = @(Get-ChildItem -Path (Join-Path $srcDir 'app') -Filter '*.ps1')
[Array]::Sort($appFiles, [System.Comparison[System.IO.FileInfo]]{ param($a, $b) [System.StringComparer]::Ordinal.Compare($a.Name, $b.Name) })

$parts = foreach ($f in $appFiles) {
    $lines = (Read-Normalized $f.FullName) -split "`n"
    $out = foreach ($line in $lines) {
        if ($line -match '^#@include (\S+)$') {
            $rel = $Matches[1]
            $inc = [System.IO.Path]::GetFullPath((Join-Path $srcDir $rel))
            if (-not $inc.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "$($f.Name): include escapes repository root: $rel"
            }
            if (-not (Test-Path -LiteralPath $inc)) { throw "$($f.Name): include not found: $rel" }
            $body = Read-Normalized $inc
            if ($body -match "(?m)^'@") { throw "$rel contains a line starting with '@ and would end the here-string early" }
            $body
        } else { $line }
    }
    $out -join "`n"
}
$merged = ($parts -join "`n") + "`n"

if ($Check) {
    $rawBytes = [System.IO.File]::ReadAllBytes($target)
    if ($rawBytes.Length -lt 3 -or $rawBytes[0] -ne 0xEF -or $rawBytes[1] -ne 0xBB -or $rawBytes[2] -ne 0xBF) {
        throw "VDOWNS_PRIME.ps1 is missing the UTF-8 BOM. Run: pwsh ./tools/Merge-Source.ps1"
    }
    $current = [System.IO.File]::ReadAllText($target, $utf8)
    if ($current.Length -gt 0 -and $current[0] -eq [char]0xFEFF) { $current = $current.Substring(1) }
    $current = $current -replace "`r`n", "`n"   # a Windows checkout may have converted LF to CRLF
    if ($current -ne $merged) {
        throw "VDOWNS_PRIME.ps1 is out of date with src/. Run: pwsh ./tools/Merge-Source.ps1"
    }
    Write-Host "VDOWNS_PRIME.ps1 is in sync with src/." -ForegroundColor Green
    return
}

[System.IO.File]::WriteAllText($target, $merged, (New-Object System.Text.UTF8Encoding($true)))
Write-Host "Wrote $target" -ForegroundColor Green
