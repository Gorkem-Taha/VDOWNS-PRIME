# VDOWNS PRIME

[![CI](https://img.shields.io/github/actions/workflow/status/Gorkem-Taha/VDOWNS-PRIME/ci.yml?branch=main&label=CI)](https://github.com/Gorkem-Taha/VDOWNS-PRIME/actions/workflows/ci.yml)
[![Version](https://img.shields.io/badge/Version-v3.5.0-2f81f7)](CHANGELOG.md)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%7C%2011%20x64-0078d4)](#requirements)
[![License](https://img.shields.io/badge/License-MIT-3fb950)](LICENSE)

Portable Windows 10/11 post-install and system configuration utility written in PowerShell and WPF.
It manages software through `winget`, applies snapshot-backed reversible system tweaks, removes
pre-installed Store packages, runs Windows repair utilities with live output, and backs up
developer environments without external runtimes or telemetry.

> [!WARNING]
> VDOWNS PRIME runs as Administrator and modifies the Windows Registry, services, power schemes,
> network DNS settings, and installed packages. Review each module before applying changes, create
> a System Restore Point first, and verify on a test system if you have strict machine policies.

---

## Requirements

- Windows 10 (build 19041+) or Windows 11, x64
- Administrator privileges (the script and executable self-elevate into an STA session)
- Windows PowerShell 5.1 (built-in) or PowerShell 7+
- [App Installer (`winget`)](https://github.com/microsoft/winget-cli/releases) for the App Center and Winget Manager tabs

---

## Download and Verify

1. Download `VDOWNS_PRIME.exe`, `apps.json`, and `SHA256SUMS` from [GitHub Releases](https://github.com/Gorkem-Taha/VDOWNS-PRIME/releases) into the same folder.
2. Verify the SHA-256 checksums before running:
   ```powershell
   Get-FileHash .\VDOWNS_PRIME.exe, .\apps.json -Algorithm SHA256
   Get-Content .\SHA256SUMS
   ```
3. Run `VDOWNS_PRIME.exe`.

The executable is compiled by GitHub Actions directly from the tagged commit after the full Linux
and Windows test suites and smoke tests pass. It is not Authenticode-signed, so Windows SmartScreen
will display an unknown-publisher prompt.

### Running from Source (`.ps1`)

If you prefer inspecting and running the script directly instead of the compiled executable:

```powershell
Set-ExecutionPolicy -ExecutionPolicy Bypass -Scope Process -Force
.\VDOWNS_PRIME.ps1
```

---

## Capabilities

### App Center & Winget Manager
- **Curated catalog (`apps.json`):** 95 packages across 7 categories (`Internet & Comms`,
  `Development`, `Office & Productivity`, `Creativity & Design`, `Utilities & Tools`,
  `Multimedia & Gaming`, `Runtimes (Essential)`). Every package ID is verified against
  `microsoft/winget-pkgs`.
- **Search & filtering:** Category filter chips and culture-invariant search across app name,
  description, and Winget ID.
- **Batch install / uninstall:** Runs `winget` with exact IDs (`-e`), `--silent`,
  `--disable-interactivity`, and optional per-package source (`msstore` for Store packages).
  Distinguishes already-installed, update-not-applicable, reboot-required (`3010`/`1641`), and
  not-installed exit codes; logs error output snippets on failure.
- **Custom apps:** The *Add App* dialog validates package IDs and `http(s)` URLs, stores user
  entries atomically in `%LOCALAPPDATA%\VDOWNS\custom-apps.json` (preserved across upgrades), and
  reloads the catalog immediately. If `apps.json` on disk is corrupted, it is backed up to
  `apps.json.corrupt.<timestamp>.bak` before falling back to the embedded catalog.
- **Winget tab:** Scan installed packages, search the Winget repository (`--query`), run per-card
  install/uninstall actions, upgrade all installed packages, and export/import Winget JSON manifests.

### System Tweaks (Reversible)
19 tweaks organized into *Essential Privacy* (4), *Interface Explorer* (9), and *Performance Power* (6):
telemetry (`DiagTrack` + `AllowTelemetry`), Advertising ID, Dark Mode (system/apps), hidden files,
file extensions, Explorer launch target, classic Win11 context menu, taskbar alignment, taskbar
search icon, Clipboard History, Sticky Keys, Hibernate, Storage Sense, Ultimate Performance power
plan, SysMain, Game DVR, System Restore Point, and O&O ShutUp10++.

- **Exact Revert:** Before a reversible tweak runs for the first time, its original Registry value
  and type (or absence), service start type/running state, Hibernate state, and active power plan
  GUID are snapshotted to `HKCU\Software\VDOWNS\TweakState`. *Revert* restores that exact state
  (updating Windows SCM via `Set-Service` before starting services) and removes the snapshot.
- **O&O ShutUp10++:** Downloaded to an isolated temp directory and launched only if Windows reports
  a valid Authenticode signature issued to O&O Software.

### Features, Maintenance & Startup Manager
- **Optional Windows features:** Enables Hyper-V Platform, WSL 2 (with Virtual Machine Platform),
  Windows Sandbox, and .NET Framework 3.5 in the background with live output, `3010` restart
  detection, and automatic disablement of Hyper-V/Sandbox on Windows Home editions.
- **Deep System Clean:** Runs `cleanmgr.exe /sagerun:777` using dedicated slot `StateFlags0777`
  with an explicit 20-handler allow-list (temp files, caches, logs, crash dumps, Delivery
  Optimization, superseded updates). Never touches Downloads, Recycle Bin, previous Windows
  installations, Windows ESD recovery files, or language packs.
- **Startup Manager:** Scans `HKCU\...\Run`, `HKLM\...\Run`, and `HKLM\...\WOW6432Node\Run`
  alongside `StartupApproved` state. Disabled entries are moved via Win32 Registry APIs
  (wildcard-safe) to `HKCU\Software\VDOWNS\DisabledStartupV2` (per-user) or
  `HKLM\Software\VDOWNS\DisabledStartupV2` (machine-wide), with strict destination allow-list
  validation on re-enable and warnings on Windows security entries (`SecurityHealth`).

### OS Debloater
- 29 pre-installed Store/MSIX package entries matched by exact or publisher-qualified package names
  (`MicrosoftTeams`, `Microsoft.Wallet`, `Disney.37853FC22B2CE`, `Microsoft.Todos`,
  `Microsoft.549981C3F5F10`, etc.) so corporate `MSTeams` and unrelated third-party Store apps are
  not matched.
- Removes packages for the current user and optionally removes provisioned copies so they do not
  return for new accounts. Skips `NonRemovable` and `IsFramework` packages.
- *Select Recommended* chooses a conservative 4-item default set (`Microsoft.GetHelp` is unchecked
  by default because Windows 11 built-in troubleshooters depend on it). Removal is not reversible
  from within the app; reinstall from Microsoft Store if needed.

### Updates, Repair & DNS
- **Software & OS updates:** Winget bulk upgrade, Microsoft Store upgrades, and Windows /
  driver-only updates via pinned `PSWindowsUpdate 2.2.1.5` (auto-bootstraps NuGet `>= 2.8.5.201`,
  resolves exclusively from `Program Files`, and verifies Authenticode signatures across every
  `.psd1`, `.psm1`, `.ps1`, `.ps1xml`, and `.dll` file before import).
- **Update Pause:** Pauses Windows Updates for 35 days (`FlightSettingsMaxPauseDays`,
  `PauseUpdatesStartTime`/`ExpiryTime`, `PauseFeatureUpdates*`, `PauseQualityUpdates*` using
  `InvariantCulture` UTC timestamps) and cleanly removes all pause keys on resume.
- **Repair tools:** Live-streamed `sfc /scannow` (UTF-16LE decoding), `dism /Online /Cleanup-Image /RestoreHealth`,
  network stack reset (`ipconfig /flushdns`, `netsh winsock reset`, `netsh int ip reset`), and
  emergency Windows Update reset (archives `SoftwareDistribution` and `catroot2` to timestamped
  `.bak` directories and restarts services in `finally`).
- **DNS Optimizer & Benchmark:** Configures Cloudflare, Google, AdGuard, or Quad9 on active
  physical adapters (excluding VPN/Wintun/virtual interfaces), applying IPv6 only on adapters where
  `ms_tcpip6` is enabled so IPv4-only adapters succeed cleanly. The background benchmark warms up
  `DnsClient`, interleaves real `Resolve-DnsName` lookups, reports median latency, and ranks
  highest-reliability resolvers first.

### Health Score & Quick Boost
- **Health Score:** 0–100 checklist across 6 baseline checks (DiagTrack service, `AllowTelemetry`
  policy, Game DVR, SysMain, System Protection / restore point, hidden file extensions), with
  deductions displayed in the tooltip.
- **Quick Boost:** Creates a System Restore Point, applies snapshot-backed privacy/UI/performance
  baselines (reversible via *System Tweaks*), and runs a symlink/reparse-point-safe `%TEMP%` clean.

### Backup & Deployment
- **Profiles (`.vdowns`):** Save and restore app, tweak, and debloat selections with schema validation.
- **Unattended Setup Script (`.ps1`):** Exports the current selection as a standalone self-elevating
  PowerShell script with TLS 1.2 enabled, parent registry key creation, exact tweak blocks, and
  exact AppX package names.
- **Developer Config Backup / Restore (`.zip`):** Archives and restores VS Code user settings and
  extension manifest (`.vsix` paths rejected on restore), Cursor user settings, `.gitconfig`,
  Windows PowerShell / PowerShell 7 profiles, Windows Terminal settings, Notepad++ settings, and
  SSH `config` (private keys are never included). Backups write atomically via `.zip.tmp`; restores
  enforce zip-slip and zip-bomb limits and copy existing files to
  `%LOCALAPPDATA%\VDOWNS\PreRestore_<timestamp>` first.

---

## System State Left on Disk / Registry

| Location | Purpose | Safe to Remove |
| --- | --- | --- |
| `HKCU\Software\VDOWNS\TweakState` | Pre-tweak snapshots for exact *Revert* | Yes (Revert then falls back to generic defaults) |
| `HKCU\Software\VDOWNS\DisabledStartupV2` | Disabled per-user startup entries | Only after re-enabling needed items |
| `HKLM\Software\VDOWNS\DisabledStartupV2` | Disabled machine-wide startup entries | Only after re-enabling needed items |
| `HKCU\Software\VDOWNS\DisabledStartup` | Disabled startup entries from v3.3.x | Only after re-enabling needed items |
| `%LOCALAPPDATA%\VDOWNS\custom-apps.json` | Custom entries added via *Add App* | Only if you no longer need custom entries |
| `%LOCALAPPDATA%\VDOWNS\PreRestore_*` | Safety copies taken before config restore | Yes, once restore is verified |
| `VolumeCaches\*\StateFlags0777` | Disk Cleanup allow-list slot (`777`) | Yes |
| Power plan `c4e0702f-b217-4220-b268-5cbd645bac82` | Ultimate Performance scheme copy | Removed automatically on *Revert* |

---

## Building from Source

```powershell
.\build.ps1               # verify source sync, BOM, catalog, syntax; compile exe + write SHA256SUMS
.\build.ps1 -SkipCompile  # run all checks without compiling
```

`build.ps1` reads the version from `$script:VdownsVersion` in `src/app/00-bootstrap.ps1`, verifies
that `VDOWNS_PRIME.ps1` matches `src/` with a UTF-8 BOM, validates `apps.json` and its embedded
copy, parses every script (including `src/lib/*.ps1` and `tools/Invoke-Lint.ps1`), compiles with
pinned **ps2exe 1.0.18**, and writes `SHA256SUMS`.

---

## Project Layout

```text
VDOWNS-PRIME/
├── VDOWNS_PRIME.ps1              # Generated single-file script (UTF-8 BOM, LF)
├── apps.json                     # Curated package catalog (also embedded as fallback)
├── vdowns.ps1                    # Legacy entry-point forwarder to VDOWNS_PRIME.ps1
├── build.ps1                     # Verification, pinned ps2exe build, SHA256SUMS
├── PSScriptAnalyzerSettings.psd1 # Linter rules (incl. PSUseCompatibleSyntax 5.1/7.0)
├── src/
│   ├── app/NN-*.ps1              # Ordered UI and module fragments
│   ├── lib/*.ps1                 # ASCII-only background/helper libraries (unit-tested)
│   └── ui/MainWindow.xaml        # WPF window markup and dark control templates
├── tools/
│   ├── Merge-Source.ps1          # Generates VDOWNS_PRIME.ps1 (-Check enforces sync + BOM)
│   └── Invoke-Lint.ps1           # Runs PSScriptAnalyzer across app, libs, build, tools
├── tests/*.Tests.ps1             # Pester 5.7.1 suites (portable + Windows integration)
└── .github/workflows/
    ├── ci.yml                    # Linux PS7 + Windows PS 5.1 tests, registry round-trip, smoke tests
    └── release.yml               # Tag-triggered verified build and GitHub Release publish
```

---

## Development & Testing

Edit files under `src/` or `apps.json` (never edit `VDOWNS_PRIME.ps1` by hand), then regenerate
and verify:

```powershell
pwsh ./tools/Merge-Source.ps1
./tools/Merge-Source.ps1 -Check
./build.ps1 -SkipCompile
./tools/Invoke-Lint.ps1
Import-Module Pester -RequiredVersion 5.7.1
Invoke-Pester ./tests
```

- All background tasks run through `Start-VdTask` (`src/app/20-core-helpers.ps1`) and pure task
  functions in `src/lib/Tasks.ps1`; external CLI tools execute through `Invoke-VdNative` /
  `Invoke-VdStream` (`src/lib/VdNative.ps1`).
- `tests/TweakState.Windows.Tests.ps1` modifies real Windows registry keys and services only when
  `VDOWNS_ALLOW_SYSTEM_TESTS=1` is set (used on throwaway CI runners; do not enable on a daily PC).
- CI (`ci.yml`) runs on Ubuntu (PowerShell 7) and Windows (Windows PowerShell 5.1), including real
  registry apply/revert round-trips, WPF XAML load tests, and `VDOWNS_SMOKE_TEST=1` startup checks
  verifying `exit code 0`, `logErrors=0`, and populated UI counts for both `.ps1` and `.exe`.
  `release.yml` re-verifies the exact release `.exe` and `SHA256SUMS` before publishing.

---

## License

Released under the [MIT License](LICENSE). See [CHANGELOG.md](CHANGELOG.md) for release history.
