[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$ErrorActionPreference = "Stop"
$ver = [version]"2.2.1.5"
$expectedDir = Join-Path $env:ProgramFiles "WindowsPowerShell\Modules\PSWindowsUpdate\$ver"

function Get-PinnedPSWUModule {
    if (-not (Test-Path -LiteralPath $expectedDir)) { return $null }
    $psd1 = Join-Path $expectedDir "PSWindowsUpdate.psd1"
    if (-not (Test-Path -LiteralPath $psd1)) { return $null }
    return [pscustomobject]@{ ModuleBase = $expectedDir; Path = $psd1 }
}

$mod = Get-PinnedPSWUModule
if (-not $mod) {
    $nuget = Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue | Where-Object { $_.Version -ge [version]'2.8.5.201' } | Select-Object -First 1
    if (-not $nuget) {
        Write-Host "Bootstrapping NuGet package provider..."
        Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope AllUsers -Force | Out-Null
    }
    Write-Host "Installing PSWindowsUpdate $ver from the PowerShell Gallery..."
    Install-Module -Name PSWindowsUpdate -RequiredVersion $ver -Repository PSGallery -Scope AllUsers -Force -AllowClobber
    $mod = Get-PinnedPSWUModule
}
if (-not $mod) { throw "PSWindowsUpdate $ver could not be installed into $expectedDir." }

# Verify Authenticode signature on every executable/script/format/type file in the module directory
$toVerify = @(Get-ChildItem -LiteralPath $mod.ModuleBase -Recurse -File | Where-Object { $_.Extension -in @('.psd1', '.psm1', '.ps1', '.ps1xml', '.dll') })
if ($toVerify.Count -lt 3) { throw "PSWindowsUpdate installation at $($mod.ModuleBase) is incomplete." }
foreach ($f in $toVerify) {
    $sig = Get-AuthenticodeSignature -FilePath $f.FullName
    if ($sig.Status -ne "Valid" -or $sig.SignerCertificate.Subject -notmatch "Michal Gajda") {
        throw "PSWindowsUpdate signature check failed on $($f.Name) ($($sig.Status)). Aborting without loading the module."
    }
}
Import-Module $mod.Path -Force
Write-Host "PSWindowsUpdate $ver loaded (signature verified across $($toVerify.Count) files)."
