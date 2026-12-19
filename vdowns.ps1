<#
.SYNOPSIS
    VDOWNS PRIME - Legacy entry point forwarder.
.DESCRIPTION
    Redirects execution to the canonical VDOWNS_PRIME.ps1 engine.
#>
[CmdletBinding()]
param(
    [Parameter(ValueFromRemainingArguments = $true)]
    $RemainingArgs
)

$baseDir = if ([string]::IsNullOrEmpty($PSScriptRoot)) { [System.AppDomain]::CurrentDomain.BaseDirectory } else { $PSScriptRoot }
$targetScript = Join-Path -Path $baseDir -ChildPath "VDOWNS_PRIME.ps1"
if (Test-Path -Path $targetScript) {
    & $targetScript @RemainingArgs
} else {
    Write-Error "VDOWNS_PRIME.ps1 not found: $targetScript"
    exit 1
}
