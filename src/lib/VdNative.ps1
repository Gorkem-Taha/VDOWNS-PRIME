# Register legacy OEM code pages (e.g. CP857 on Turkish Windows) on PowerShell 7 / .NET Core.
try { [System.Text.Encoding]::RegisterProvider([System.Text.CodePagesEncodingProvider]::Instance) } catch { Write-Verbose "CodePagesEncodingProvider registration skipped." }

function Get-VdProcessEncoding([string]$Encoding) {
    if ($Encoding -eq 'UTF8') { return (New-Object System.Text.UTF8Encoding($false)) }
    if ($Encoding -eq 'UTF16' -or $Encoding -eq 'Unicode') { return [System.Text.Encoding]::Unicode }
    try {
        return [System.Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
    } catch {
        return (New-Object System.Text.UTF8Encoding($false))
    }
}

# Windows CommandLineToArgvW-compliant quoting: double backslashes before quotes and before the closing quote.
function Format-VdNativeArg([string]$Value) {
    if ($null -eq $Value -or $Value -eq '') { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $escaped = ($Value -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

function Format-VdNativeArgList([string[]]$ArgList) {
    (@($ArgList) | ForEach-Object { Format-VdNativeArg $_ }) -join ' '
}

function Test-VdWingetPackageId([string]$Id) {
    if ([string]::IsNullOrWhiteSpace($Id)) { return $false }
    if ($Id.Length -gt 128) { return $false }
    if ($Id -match '[\x00-\x1F\x7F"''\s\\]' -or $Id.StartsWith('-')) { return $false }
    if ($Id -match '^[A-Za-z0-9][A-Za-z0-9_\-\+]*(\.[A-Za-z0-9_\-\+]+)+$') { return $true }
    if ($Id -match '^[A-Za-z0-9]{12}$') { return $true }
    return $false
}

function Test-VdHttpUrl([string]$Url) {
    if ([string]::IsNullOrWhiteSpace($Url)) { return $false }
    if ($Url -match '[\x00-\x1F\x7F\s"]') { return $false }
    $uri = $null
    if (-not [System.Uri]::TryCreate($Url, [System.UriKind]::Absolute, [ref]$uri)) { return $false }
    if ($uri.Scheme -ne 'http' -and $uri.Scheme -ne 'https') { return $false }
    return (-not [string]::IsNullOrWhiteSpace($uri.Host) -and $uri.Host -ne '.')
}

function Invoke-VdNative {
    param(
        [string]$File,
        [string[]]$ArgList = @(),
        [string]$Encoding = '',
        [int]$TimeoutMs = 0
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $File
    $psi.Arguments = Format-VdNativeArgList $ArgList
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $enc = Get-VdProcessEncoding $Encoding
    $psi.StandardOutputEncoding = $enc
    $psi.StandardErrorEncoding = $enc
    $proc = $null
    try {
        $proc = [System.Diagnostics.Process]::Start($psi)
        try { $proc.StandardInput.Close() } catch { Write-Verbose "Stdin close skipped." }
        $errTask = $proc.StandardError.ReadToEndAsync()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        if ($TimeoutMs -gt 0) {
            if (-not $proc.WaitForExit($TimeoutMs)) {
                try { $proc.Kill() } catch { Write-Verbose "Kill after timeout skipped." }
                throw "Process '$File' timed out after $TimeoutMs ms."
            }
        } else {
            $proc.WaitForExit()
        }
        $out = $outTask.GetAwaiter().GetResult()
        $err = $errTask.GetAwaiter().GetResult()
        [pscustomobject]@{
            ExitCode = $proc.ExitCode
            Output   = ($out -replace "`0", '')
            Error    = ($err -replace "`0", '')
        }
    } finally {
        if ($proc) {
            if (-not $proc.HasExited) { try { $proc.Kill() } catch { Write-Verbose "Cleanup kill skipped." } }
            $proc.Dispose()
        }
    }
}

# Inside runspaces that load this library, `powercfg` resolves to this hidden wrapper.
function powercfg {
    $r = Invoke-VdNative 'powercfg.exe' ([string[]]$args)
    $global:LASTEXITCODE = $r.ExitCode
    if ($r.ExitCode -ne 0 -and $r.Error) { Write-Error ("powercfg: " + $r.Error.Trim()) }
    $r.Output -split "`r?`n" | Where-Object { $_ -ne '' }
}

# Parse winget's fixed-width tables (list/search) by the header's column offsets instead of
# splitting on runs of spaces, which broke on truncated names and adjacent columns.
function ConvertFrom-VdWingetTable([string]$Text) {
    # Normalize CRLF first; a bare CR inside a line is winget's progress redraw, keep the last non-empty segment
    $lines = @(($Text -replace "`r`n", "`n") -split "`n" | ForEach-Object {
        $segs = @($_ -split "`r" | Where-Object { $_ -ne '' })
        if ($segs.Count -gt 0) { $segs[-1] } else { '' }
    })
    $sep = -1
    for ($i = 1; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^\s*-{10,}\s*$') { $sep = $i; break } }
    if ($sep -lt 1) { return }
    # Columns are separated by at least two spaces, so multi-word localized headers stay together
    $headerMatches = @([regex]::Matches($lines[$sep - 1], '(?:^|(?<=\s{2}))\S+(?: \S+)*'))
    $starts = @($headerMatches | ForEach-Object { $_.Index })
    $headers = @($headerMatches | ForEach-Object { $_.Value.Trim() })
    if ($starts.Count -lt 3) { return }
    for ($i = $sep + 1; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        if ([string]::IsNullOrWhiteSpace($l)) { break }   # a blank line ends the table
        $cells = for ($c = 0; $c -lt $starts.Count; $c++) {
            $a = $starts[$c]
            $b = if ($c + 1 -lt $starts.Count) { $starts[$c + 1] } else { $l.Length }
            if ($a -ge $l.Length) { '' } else { $l.Substring($a, [math]::Min($b, $l.Length) - $a).Trim() }
        }
        $cells = @($cells)
        if (-not $cells[1]) { continue }
        $src = ''
        if ($starts.Count -ge 5) {
            $src = $cells[-1]
        } elseif ($starts.Count -eq 4) {
            $lastHdr = $headers[-1]
            $lastVal = $cells[3]
            if ($lastHdr -notmatch '^(Available|Match)' -and $lastVal -notmatch '^\d+(\.\d+)+' -and $lastVal -notmatch '^<\s*\d') {
                $src = $lastVal
            }
        }
        @{ Name = $cells[0]; Id = $cells[1]; Version = $cells[2]; Source = $src }
    }
}
