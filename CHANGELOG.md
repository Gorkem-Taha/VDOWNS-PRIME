# Changelog

All notable changes to VDOWNS PRIME. Format based on [Keep a Changelog](https://keepachangelog.com/),
versions follow [Semantic Versioning](https://semver.org/).

## [3.5.0] - 2026-12-19

Security, reliability, Turkish/Windows 11 compatibility, test coverage and CI/release hardening
following a full codebase, GitHub and documentation audit.

### Security / data safety
- **Startup manager:** `SourcePath` is strictly validated against the allowed `Run` registry keys
  before re-enabling; machine (`HKLM`) entries are stored in `HKLM\Software\VDOWNS\DisabledStartupV2`
  so user-writable `HKCU` cannot redirect elevated writes, and Win32 Registry APIs eliminate
  PowerShell `-Name` wildcard hazards.
- **Native command runner (`Invoke-VdNative` / `Invoke-VdStream`):** Windows `CommandLineToArgvW`
  backslash/quote escaping prevents argument injection; `winget search` passes `--query`;
  Winget card actions pass argument arrays (`-ArgList`) instead of raw command strings; stdin is
  closed and process handles are disposed in `finally`.
- **Safe temp cleanup (`Clear-VdTempDirectory`):** validates target path (non-empty, rooted,
  non-root, not a reparse point) and skips NTFS junctions/symlinks and active VDOWNS folders.
- **Corrupted `apps.json` protection:** corrupted disk catalogs are backed up to
  `apps.json.corrupt.<timestamp>.bak` instead of being silently overwritten; custom apps are saved
  atomically to `%LOCALAPPDATA%\VDOWNS\custom-apps.json` so upgrades never wipe them.
- **Debloater patterns:** narrowed from broad `*Teams*` / `*Wallet*` / `*Disney*` / `*Todos*`
  wildcards to exact package names (`MicrosoftTeams`, `Microsoft.Wallet`, `Disney.37853FC22B2CE`,
  `Microsoft.Todos`, `Microsoft.549981C3F5F10`), preventing accidental removal of corporate
  `MSTeams` or third-party Store apps; `Microsoft.GetHelp` is no longer selected by default;
  `Microsoft.ZuneMusic` is labeled accurately for Windows 11 Media Player; `Xbox Identity Provider`
  is split with a Game Pass/Store sign-in warning.
- **PSWindowsUpdate bootstrap:** automatically installs NuGet (`>= 2.8.5.201`) in non-interactive
  mode, pins `-Repository PSGallery`, loads only from `Program Files`, and verifies Authenticode
  signatures across every `.psd1`/`.psm1`/`.ps1`/`.ps1xml`/`.dll` file in the module directory.
- **Backup & restore:** unique GUID work directories with `finally` cleanup, atomic `.zip.tmp`
  replacement (never deletes an existing archive on empty backup), zip-bomb limits (entry count and
  total uncompressed size), `-ErrorAction Stop` on restore copies, and `.vsix` rejection during
  VS Code extension reinstall.

### Fixed
- **Exact service revert:** `Restore-VdTweakState` restores service start type through Windows SCM
  (`Set-Service`) before calling `Start-Service -ErrorAction Stop`, fixing silent Error 1058 failures.
- **Ultimate Performance revert:** checks plan existence before `powercfg /delete` and clears
  `$LASTEXITCODE` so already-removed plans do not report a false failure.
- **Quick Boost:** now records `TweakState` snapshots for Revert, reports Restore Point errors/24h
  skips honestly, creates missing parent keys and refreshes Explorer when UI settings change.
- **Turkish Windows & locale fixes:** `sfc /scannow` streams as UTF-16LE instead of CP857 mojibake;
  PowerShell 7 registers `CodePagesEncodingProvider`; App Center and Winget searches use
  `.ToLowerInvariant()` (fixing Turkish `I` -> `ı`); Update Pause uses `InvariantCulture` for
  ISO-8601 timestamps and sets/clears `PauseUpdatesStartTime` and `FlightSettingsMaxPauseDays`.
- **Winget handling:** distinguishes `PACKAGE_ALREADY_INSTALLED` (`-1978335135`),
  `UPDATE_NOT_APPLICABLE` (`-1978335189`), reboot-required (`3010`/`1641`/`-1978334967`) and
  uninstall not-found (`-1978335212`); logs error output snippets on failure; passes
  `--disable-interactivity` (and `--silent` on bulk upgrades); improves multi-word localized table
  headers and bare `\r` parsing.
- **DNS:** separates IPv4 and IPv6 so IPv6-disabled adapters still apply IPv4 cleanly; prefers
  physical adapters and excludes Wintun/WARP/VMnet/NordLynx/AnyConnect/Bluetooth; DNS benchmark
  warms up `DnsClient`, uses median latency and ranks full-success resolvers first.
- **Windows Features & Maintenance:** returns non-zero / `3010` exit codes, disables buttons while
  running, disables Hyper-V/Sandbox on Home edition, moves Deep Clean to `StateFlags0777`, and
  archives `SoftwareDistribution`/`catroot2` safely with `try/finally` service restart.
- **Bootstrap & Shell:** preserves drive root paths (`C:\`), keeps current PowerShell host and
  working directory on elevation, checks STA apartment state, detects Windows 11 OS name from build
  number (`>= 22000`), uses `$env:SystemDrive`, warns before closing with active background tasks,
  and disposes runspaces cleanly.
- **UI & Catalog:** dark-themed `ComboBox` template, lower DPI-safe `MinHeight`, keyboard focus
  visuals, dynamic catalog counts, live `lblLogCount` and auto-expanding console drawer, description
  search, selection counts + uninstall preview, and updated `apps.json` (`GIMP.GIMP.3`, `.NET 10
  Desktop`, `Eclipse Temurin 21 JRE`, WhatsApp `msstore` source, updated `Devolutions/UniGetUI` URL).
- **LICENSE:** removed stray markdown fence so GitHub detects the MIT license properly.

### Development / CI
- `ci.yml` verifies `Merge-Source -Check` before linting, enforces `logErrors=0` and exit code `0`
  in `.ps1`/`.exe` smoke tests, and checks catalog counts dynamically.
- `release.yml` uses least-privilege `contents: read` for build, smoke-tests and hash-verifies the
  exact release `.exe`, and publishes it from a separate `publish` job.
- `Merge-Source.ps1 -Check` verifies UTF-8 BOM and ordinal ordering; `build.ps1` parses `src/lib`
  and `tools/Invoke-Lint.ps1`; `PSScriptAnalyzerSettings.psd1` enables `PSUseCompatibleSyntax` (5.1/7.0).
- Expanded Pester tests: ASCII-safe `VdNative.Tests.ps1` (fixes silent Windows PS 5.1 mojibake),
  Windows quoting and `Invoke-VdStream` tests, zip-slip/zip-bomb/PreRestore tests, safe temp
  cleanup tests, corrupt snapshot recovery, and dated `CHANGELOG` + `src/lib` ASCII enforcement.

- Removed redundant `legacy/` v2.0 archive directory (preserved in git tag `v2.0.0`) and obsolete
  `src/app/51-tweak-state.ps1` placeholder fragment.
- Rewrote `README.md` to match the exact `v3.5.0` behavior, counts, paths, and verification workflow.

## [3.4.0] - 2026-11-13

A reliability and safety release based on a full code review. Several features advertised in 3.3.x
did not work; they are fixed here.

### Fixed
- **Add App wizard** could never save (its category list was empty).
- **Debloater "Select Recommended"** selected everything and immediately cleared it again; a
  separate *Clear Selection* button was added.
- **Unattended script generator** exported only 7 of 19 tweaks and used display labels as package
  patterns, so almost nothing was removed. It now embeds the exact tweak code and real patterns.
- **15 catalog IDs** did not exist in winget (Signal, AnyDesk, Krita, Ditto, ImageGlass, Python, …);
  Wallpaper Engine and LosslessCut (not on winget) were replaced with Lively Wallpaper and Shotcut,
  Meslo Nerd Font with JetBrainsMono Nerd Font;
  UniGetUI moved to `Devolutions.UniGetUI`.
- **Developer backup** aborted at the PowerShell profile step; Cursor settings were backed up but
  never restored.
- Health score was not refreshed after Quick Boost; feature/maintenance headings were not shown;
  *Update Drivers* installed all updates instead of drivers only.
- Tweak failures were logged as SUCCESS; tweaks now stop on errors and check exit codes.
- File dialogs failed when running the `.ps1` directly (WinForms was not loaded); handlers relied
  on closures that cannot see script functions when started with `-File`.
- Background tasks leaked timers/runspaces; errors in background tasks were swallowed.
- Winget list/search parsing broke on truncated names and adjacent columns.
- `winget install --force` reinstalled already installed apps.
- Possible deadlock when a tool wrote a lot to stderr; console windows flashing in the exe.
- Script saved as UTF-8 without BOM (garbled UI text in Windows PowerShell 5.1).

### Security / data safety
- **Revert** restores the exact pre-tweak state (snapshots in `HKCU\Software\VDOWNS\TweakState`)
  instead of writing fixed values.
- **Deep Clean** uses a safe allow-list; it previously selected every Disk Cleanup handler,
  including Downloads, previous Windows installations and ESD recovery files.
- O&O ShutUp10 runs only with a valid O&O Software signature.
- PSWindowsUpdate pinned to 2.2.1.5 and signature-checked; `-SkipPublisherCheck` removed.
- Startup manager keeps each entry's origin (HKCU/HKLM/WOW6432Node) and value type.
- Backup restore: confirmation, zip-slip protection, automatic copy of the current files.
- Catalog web links open only `http(s)` URLs.
- Warning when the app is elevated as a different account than the signed-in user.
- Build pins ps2exe 1.0.18; CI actions pinned to commit SHAs; releases ship `SHA256SUMS`.

### Added
- Category filter chips and a busy indicator on the Winget tab.
- Optional removal of provisioned Store packages (new user accounts).
- DNS: IPv6 resolvers, all active adapters, real lookup benchmark in the background.
- WSL 2 also enables Virtual Machine Platform; Home edition hint for Hyper-V/Sandbox.
- Single version source (`$script:VdownsVersion`), used by the UI, generated scripts and the build.

### Development
- Source split into `src/app` fragments, `src/lib` helper libraries and `src/ui/MainWindow.xaml`;
  `tools/Merge-Source.ps1` generates the single-file `VDOWNS_PRIME.ps1` (verified byte-identical
  when introduced) and embeds `apps.json` directly, so the fallback catalog can no longer drift.
- Pester 5 test suites (catalog, source rules, native runner, winget parser, tweak snapshot/revert,
  generators, UI filter, WPF load) and a CI workflow on Linux + Windows PowerShell 5.1 with a real
  registry round trip and smoke tests of the `.ps1` and the compiled exe; releases require CI.
- `VDOWNS_SMOKE_TEST=1` startup mode for automated testing (no dialogs, writes a report, exits).
- Code quality pass: every background job (install/uninstall, winget scan/search, tweaks, debloat,
  backup, restore, Quick Boost, live console) runs through one `Start-VdTask` launcher and a
  unit-tested task library (`src/lib/Tasks.ps1`) instead of 11 hand-rolled runspaces and 26
  inline `Dispatcher.Invoke` blocks; controls live in script scope only (no globals, no alias
  table); cached frozen brushes; named parameters; PSScriptAnalyzer clean (208 -> 0 findings) and
  enforced in CI; a Windows test proves background-to-UI logging on a real WPF window.
- `apps.json` fallback write no longer reports success when it failed; link/clipboard/DNS-cache
  failures are logged instead of silently ignored.

### Removed
- Compiled exe and duplicate `Source/` copies from the repository (the exe is a release asset).
- Unreachable handlers for buttons that no longer exist in the UI.

## [3.3.1] - 2026-09-05
- Null-safe control lookups, line ending normalization, dispatcher hardening.

## [3.3.0] - 2026-09-04
- PC health score and Quick Boost, DNS switcher, startup manager, custom app wizard,
  35-day Windows Update pause, GitHub Actions release workflow.

## [3.2.0] - 2026-09-04
- Fluent-style interface with vector icons, live CPU/RAM/disk telemetry, collapsible log.

## [3.1.0] - 2026-09-04
- Embedded fallback catalog, asynchronous developer backup, unattended setup script generator.

## [3.0.0] - 2026-09-04
- Rewrite from WinForms to WPF with background runspaces and a winget manager.

## [2.0.0] - 2025-12-23
- WinForms release (preserved in git tag `v2.0.0`).
