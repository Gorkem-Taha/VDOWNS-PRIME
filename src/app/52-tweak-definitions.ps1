# The OO ShutUp10 binary only runs if Windows reports a valid Authenticode signature from O&O Software.
$essentialTweaks = @(
    @{Name="Create Restore Point"; Tag="Essential"; NeedsExplorerRestart=$false;
      Desc="Enables System Protection on the OS drive and creates a restore point (Windows limits to 1 per 24h).";
      Do={ $drv = if ($env:SystemDrive) { "$($env:SystemDrive)\" } else { "C:\" }; Enable-ComputerRestore -Drive $drv -ErrorAction Stop; Checkpoint-Computer -Description "VDOWNSPrimeRestore" -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop };
      Undo={ throw "Restore points are not removed automatically; use System Protection to manage them." } },
    @{Name="Run OO ShutUp10"; Tag="Essential"; NeedsExplorerRestart=$false;
      Desc="Downloads O&O ShutUp10++, verifies its O&O Software Authenticode signature, and launches it.";
      Do={ [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; $url = "https://dl5.oo-software.com/files/ooshutup10/OOSU10.exe"; $dir = Join-Path $env:TEMP ("VDOWNS_OOSU_" + [guid]::NewGuid().ToString("N")); New-Item -ItemType Directory -Path $dir -Force | Out-Null; $exe = Join-Path $dir "OOSU10.exe"; Invoke-WebRequest -Uri $url -OutFile $exe -UseBasicParsing -ErrorAction Stop; $sig = Get-AuthenticodeSignature -FilePath $exe; if ($sig.Status -ne "Valid" -or $sig.SignerCertificate.Subject -notmatch "O&O Software") { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue; throw "OOSU10.exe signature check failed ($($sig.Status)); file deleted, not executed." }; Start-Process -FilePath $exe };
      Undo={ throw "Open O&O ShutUp10 and use its own undo to revert its settings." } },
    @{Name="Disable Telemetry"; Tag="Essential"; NeedsExplorerRestart=$false;
      Desc="Stops/disables DiagTrack telemetry service and sets AllowTelemetry policy to 0.";
      State=@(@{Svc="DiagTrack"}, @{Reg="HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection"; Name="AllowTelemetry"});
      Do={ $p = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "AllowTelemetry" -Value 0; if (Get-Service DiagTrack -ErrorAction SilentlyContinue) { Stop-Service DiagTrack -Force -ErrorAction Stop; Set-Service DiagTrack -StartupType Disabled -ErrorAction Stop } };
      Undo={ $p = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection"; if (Test-Path -LiteralPath $p) { Remove-ItemProperty -Path $p -Name "AllowTelemetry" -Force -ErrorAction SilentlyContinue }; if (Get-Service DiagTrack -ErrorAction SilentlyContinue) { Set-Service DiagTrack -StartupType Automatic -ErrorAction Stop; Start-Service DiagTrack -ErrorAction Stop } } },
    @{Name="Disable Ad ID"; Tag="Essential"; NeedsExplorerRestart=$false;
      Desc="Turns off Windows Advertising ID for the current user.";
      State=@(@{Reg="HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo"; Name="Enabled"});
      Do={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "Enabled" -Value 0 };
      Undo={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "Enabled" -Value 1 } }
)

$uiTweaks = @(
    @{Name="Dark Mode (System)"; Tag="UI"; NeedsExplorerRestart=$true;
      Desc="Switches Windows shell/taskbar theme to Dark Mode.";
      State=@(@{Reg="HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize"; Name="SystemUsesLightTheme"});
      Do={ $p = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "SystemUsesLightTheme" -Value 0 };
      Undo={ $p = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "SystemUsesLightTheme" -Value 1 } },
    @{Name="Dark Mode (Apps)"; Tag="UI"; NeedsExplorerRestart=$true;
      Desc="Switches UWP/Win32 apps default theme to Dark Mode.";
      State=@(@{Reg="HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize"; Name="AppsUseLightTheme"});
      Do={ $p = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "AppsUseLightTheme" -Value 0 };
      Undo={ $p = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "AppsUseLightTheme" -Value 1 } },
    @{Name="Show Hidden Files"; Tag="UI"; NeedsExplorerRestart=$true;
      Desc="Displays hidden files and folders in File Explorer.";
      State=@(@{Reg="HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name="Hidden"});
      Do={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "Hidden" -Value 1 };
      Undo={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "Hidden" -Value 2 } },
    @{Name="Show File Extensions"; Tag="UI"; NeedsExplorerRestart=$true;
      Desc="Shows known file extensions in File Explorer (security best practice).";
      State=@(@{Reg="HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name="HideFileExt"});
      Do={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "HideFileExt" -Value 0 };
      Undo={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "HideFileExt" -Value 1 } },
    @{Name="Launch to 'This PC'"; Tag="UI"; NeedsExplorerRestart=$true;
      Desc="Opens File Explorer to This PC instead of Quick Access / Home.";
      State=@(@{Reg="HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name="LaunchTo"});
      Do={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "LaunchTo" -Value 1 };
      Undo={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "LaunchTo" -Value 2 } },
    @{Name="Classic Context Menu"; Tag="UI"; NeedsExplorerRestart=$true;
      Desc="Restores the full classic right-click menu on Windows 11 (Windows 11 only).";
      State=@(@{Key="HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}"});
      Do={ $k = "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32"; New-Item -Path $k -Force | Out-Null; Set-Item -Path $k -Value "" };
      Undo={ Remove-Item -Path "HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}" -Recurse -Force -ErrorAction SilentlyContinue } },
    @{Name="Align Taskbar Left"; Tag="UI"; NeedsExplorerRestart=$true;
      Desc="Aligns taskbar icons to the left (Windows 11 only).";
      State=@(@{Reg="HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name="TaskbarAl"});
      Do={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "TaskbarAl" -Value 0 };
      Undo={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "TaskbarAl" -Value 1 } },
    @{Name="Hide Search Icon"; Tag="UI"; NeedsExplorerRestart=$true;
      Desc="Hides the Search box/icon from the taskbar.";
      State=@(@{Reg="HKCU:\Software\Microsoft\Windows\CurrentVersion\Search"; Name="SearchboxTaskbarMode"});
      Do={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Search"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "SearchboxTaskbarMode" -Value 0 };
      Undo={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Search"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "SearchboxTaskbarMode" -Value 1 } },
    @{Name="Clipboard History"; Tag="UI"; NeedsExplorerRestart=$false;
      Desc="Enables Windows Clipboard History (Win+V).";
      State=@(@{Reg="HKCU:\Software\Microsoft\Windows\CurrentVersion\Clipboard"; Name="EnableClipboardHistory"});
      Do={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Clipboard"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "EnableClipboardHistory" -Value 1 };
      Undo={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Clipboard"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "EnableClipboardHistory" -Value 0 } }
)

$perfTweaks = @(
    @{Name="Disable Sticky Keys"; Tag="Power"; NeedsExplorerRestart=$false;
      Desc="Disables the 5x Shift Sticky Keys prompt (takes effect after sign-out/restart).";
      State=@(@{Reg="HKCU:\Control Panel\Accessibility\StickyKeys"; Name="Flags"});
      Do={ $p = "HKCU:\Control Panel\Accessibility\StickyKeys"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "Flags" -Value "506" };
      Undo={ $p = "HKCU:\Control Panel\Accessibility\StickyKeys"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "Flags" -Value "510" } },
    @{Name="Enable Hibernate"; Tag="Power"; NeedsExplorerRestart=$false;
      Desc="Enables Windows Hibernate (creates hiberfil.sys).";
      State=@(@{Hibernate=$true});
      Do={ powercfg /hibernate on };
      Undo={ powercfg /hibernate off } },
    @{Name="Storage Sense"; Tag="Power"; NeedsExplorerRestart=$false;
      Desc="Enables automatic temporary file cleanup via Windows Storage Sense.";
      State=@(@{Reg="HKCU:\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy"; Name="01"});
      Do={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "01" -Value 1 };
      Undo={ $p = "HKCU:\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy"; if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }; Set-ItemProperty -Path $p -Name "01" -Value 0 } },
    @{Name="Ultimate Performance"; Tag="Power"; NeedsExplorerRestart=$false;
      Desc="Activates Ultimate Performance power scheme (desktops/plugged-in; may be unavailable on Modern Standby laptops).";
      State=@(@{PowerPlan=$true});
      Do={ $g = "c4e0702f-b217-4220-b268-5cbd645bac82"; if ((powercfg /list | Out-String) -notmatch $g) { powercfg -duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61 $g | Out-Null }; powercfg /setactive $g };
      Undo={ $g = "c4e0702f-b217-4220-b268-5cbd645bac82"; powercfg /setactive 381b4222-f694-41f0-9685-ff5bb260df2e; if ((powercfg /list | Out-String) -match $g) { powercfg /delete $g 2>$null | Out-Null; $global:LASTEXITCODE = 0 } } },
    @{Name="Disable SysMain"; Tag="Power"; NeedsExplorerRestart=$false;
      Desc="Stops and disables SysMain (Superfetch) preloading service.";
      State=@(@{Svc="SysMain"});
      Do={ if (Get-Service SysMain -ErrorAction SilentlyContinue) { Stop-Service SysMain -Force -ErrorAction Stop; Set-Service SysMain -StartupType Disabled -ErrorAction Stop } };
      Undo={ if (Get-Service SysMain -ErrorAction SilentlyContinue) { Set-Service SysMain -StartupType Automatic -ErrorAction Stop; Start-Service SysMain -ErrorAction Stop } } },
    @{Name="Disable Game DVR"; Tag="Power"; NeedsExplorerRestart=$false;
      Desc="Disables Xbox Game DVR background recording and capture policies.";
      State=@(
          @{Reg="HKCU:\System\GameConfigStore"; Name="GameDVR_Enabled"},
          @{Reg="HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR"; Name="AppCaptureEnabled"},
          @{Reg="HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR"; Name="AllowGameDVR"}
      );
      Do={
          foreach ($k in @("HKCU:\System\GameConfigStore", "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR", "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR")) { if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force | Out-Null } }
          Set-ItemProperty -Path "HKCU:\System\GameConfigStore" -Name "GameDVR_Enabled" -Value 0
          Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR" -Name "AppCaptureEnabled" -Value 0
          Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR" -Name "AllowGameDVR" -Value 0
      };
      Undo={
          foreach ($k in @("HKCU:\System\GameConfigStore", "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR")) { if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force | Out-Null } }
          Set-ItemProperty -Path "HKCU:\System\GameConfigStore" -Name "GameDVR_Enabled" -Value 1
          Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR" -Name "AppCaptureEnabled" -Value 1
          if (Test-Path -LiteralPath "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR") { Remove-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR" -Name "AllowGameDVR" -Force -ErrorAction SilentlyContinue }
      } }
)
