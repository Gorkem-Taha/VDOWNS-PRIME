<#
.SYNOPSIS
    VDOWNS PRIME - System Architect (WPF Edition). Version: see $script:VdownsVersion below.
.DESCRIPTION
    Advanced System Configuration Tool built with PowerShell + WPF.
    Features: App Center, System Tweaks, Windows Features, Debloater, Update & Repair Center, Backup & Restore Center, Winget Manager.

    Build the standalone exe with .\build.ps1 (pinned ps2exe, checks, SHA256SUMS).
#>

$ErrorActionPreference = "Continue"

# Single source of truth for the version (build.ps1 reads this line for the exe metadata)
$script:VdownsVersion = "3.5.0"

# CI smoke test: VDOWNS_SMOKE_TEST=1 loads the whole UI, writes a report and closes itself
# without any dialog (see .github/workflows/ci.yml). Inert in normal use.
$script:SmokeTest = ($env:VDOWNS_SMOKE_TEST -eq '1')
$script:SmokeReport = if ($env:VDOWNS_SMOKE_REPORT) { $env:VDOWNS_SMOKE_REPORT } else { Join-Path $env:TEMP 'vdowns-smoke.txt' }

# =============================================================================
# 1. ADMINISTRATION AND SECURITY CONTROL
# =============================================================================

if ([string]::IsNullOrEmpty($PSScriptRoot)) {
    $ScriptPath = [System.AppDomain]::CurrentDomain.BaseDirectory
} else {
    $ScriptPath = $PSScriptRoot
}
# Preserve drive roots like C:\ so Join-Path does not produce drive-relative C:apps.json
if ($ScriptPath -notmatch '^[A-Za-z]:\\$') {
    $ScriptPath = $ScriptPath.TrimEnd('\')
}

$isElevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]"Administrator")
$needsSta = ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA)

if (-not $isElevated -or $needsSta) {
    $verb = if (-not $isElevated) { 'RunAs' } else { $null }
    try {
        if ([string]::IsNullOrEmpty($PSCommandPath)) {
            $exePath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
            if ($exePath -match '(^|\\)(powershell|pwsh)\.exe$') {
                throw "In-memory execution requires an elevated STA PowerShell session. Save VDOWNS_PRIME.ps1 and run it with -STA."
            }
            $sp = @{ FilePath = $exePath; WorkingDirectory = $ScriptPath }
            if ($verb) { $sp.Verb = $verb }
            Start-Process @sp
        } else {
            $hostExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }
            $sp = @{
                FilePath         = $hostExe
                ArgumentList     = "-STA -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
                WorkingDirectory = $ScriptPath
            }
            if ($verb) { $sp.Verb = $verb }
            Start-Process @sp
        }
    } catch {
        $msg = "Administrator privileges (STA mode) are required to run VDOWNS PRIME.`n$($_.Exception.Message)"
        try {
            Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue
            [System.Windows.MessageBox]::Show($msg, "VDOWNS PRIME", "OK", "Warning") | Out-Null
        } catch {
            Write-Host "ERROR: $msg" -ForegroundColor Red
        }
    }
    Exit
}

# =============================================================================
# 2. LOAD ASSEMBLIES
# =============================================================================
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms

# High-Performance Native Win32 Telemetry Subsystem (Zero-blocking, 0.05ms execution)
$script:NativeSysInfoError = $null
if (-not ('NativeSysInfo' -as [type])) {
    try {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class NativeSysInfo {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Auto)]
    public class MEMORYSTATUSEX {
        public uint dwLength;
        public uint dwMemoryLoad;
        public ulong ullTotalPhys;
        public ulong ullAvailPhys;
        public ulong ullTotalPageFile;
        public ulong ullAvailPageFile;
        public ulong ullTotalVirtual;
        public ulong ullAvailVirtual;
        public ulong ullAvailExtendedVirtual;
        public MEMORYSTATUSEX() { this.dwLength = (uint)Marshal.SizeOf(typeof(MEMORYSTATUSEX)); }
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Auto, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool GlobalMemoryStatusEx([In, Out] MEMORYSTATUSEX lpBuffer);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool GetSystemTimes(out long lpIdleTime, out long lpKernelTime, out long lpUserTime);

    private static long _prevIdle = 0;
    private static long _prevKernel = 0;
    private static long _prevUser = 0;
    private static bool _hasBaseline = false;

    public static int GetCpuLoad() {
        long idle, kernel, user;
        if (!GetSystemTimes(out idle, out kernel, out user)) return 0;
        if (!_hasBaseline) {
            _prevIdle = idle; _prevKernel = kernel; _prevUser = user;
            _hasBaseline = true;
            return 0;
        }
        long usr = user - _prevUser;
        long ker = kernel - _prevKernel;
        long idl = idle - _prevIdle;
        _prevIdle = idle; _prevKernel = kernel; _prevUser = user;
        long sys = usr + ker;
        if (sys <= 0) return 0;
        int load = (int)((sys - idl) * 100 / sys);
        return Math.Max(0, Math.Min(100, load));
    }

    public static MEMORYSTATUSEX GetMemory() {
        MEMORYSTATUSEX mem = new MEMORYSTATUSEX();
        if (!GlobalMemoryStatusEx(mem)) return null;
        return mem;
    }
}
'@ -ErrorAction Stop
    } catch {
        $script:NativeSysInfoError = $_.Exception.Message
    }
}

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

try {
