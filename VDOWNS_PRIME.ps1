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
# =============================================================================
# 3. XAML INTERFACE DEFINITION
# =============================================================================
[xml]$xaml = @'
<Window
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    Title="VDOWNS PRIME | Fluent System Architect"
    Width="1320" Height="820"
    WindowStartupLocation="CenterScreen"
    WindowState="Maximized"
    Background="#0D1117"
    Foreground="#E6EDF3"
    FontFamily="Segoe UI"
    MinWidth="840" MinHeight="560">

    <Window.Resources>

        <!-- MODERN SIDEBAR BUTTON WITH SVG PATH -->
        <Style x:Key="SidebarBtn" TargetType="Button">
            <Setter Property="Foreground" Value="#8B949E"/>
            <Setter Property="FontSize" Value="13.5"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="HorizontalContentAlignment" Value="Left"/>
            <Setter Property="Margin" Value="8,2"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Grid>
                            <Border x:Name="bd" Background="Transparent" CornerRadius="8" Padding="12,10">
                                <ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/>
                            </Border>
                            <Border x:Name="activeIndicator" Width="3" Height="20" Background="#58A6FF"
                                    CornerRadius="1.5" HorizontalAlignment="Left" VerticalAlignment="Center"
                                    Margin="2,0,0,0" Visibility="Collapsed"/>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="#161B22"/>
                                <Setter Property="Foreground" Value="#E6EDF3"/>
                            </Trigger>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="bd" Property="BorderBrush" Value="#58A6FF"/>
                                <Setter TargetName="bd" Property="BorderThickness" Value="1"/>
                            </Trigger>
                            <Trigger Property="Tag" Value="Active">
                                <Setter TargetName="bd" Property="Background" Value="#1C2128"/>
                                <Setter TargetName="activeIndicator" Property="Visibility" Value="Visible"/>
                                <Setter Property="Foreground" Value="#58A6FF"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- ROUNDED ACTION BUTTON -->
        <Style x:Key="RoundedBtn" TargetType="Button">
            <Setter Property="Foreground" Value="White"/>
            <Setter Property="FontFamily" Value="Segoe UI"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Grid>
                            <Border x:Name="bg" Background="{TemplateBinding Background}"
                                    CornerRadius="8"/>
                            <Border x:Name="hoverOverlay" Background="White" CornerRadius="8" Opacity="0"/>
                            <ContentPresenter x:Name="cp" HorizontalAlignment="Center" VerticalAlignment="Center"
                                              Margin="{TemplateBinding Padding}"/>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="hoverOverlay" Property="Opacity" Value="0.1"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="hoverOverlay" Property="Opacity" Value="0.2"/>
                            </Trigger>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="bg" Property="BorderBrush" Value="#58A6FF"/>
                                <Setter TargetName="bg" Property="BorderThickness" Value="1.5"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="bg" Property="Opacity" Value="0.4"/>
                                <Setter TargetName="cp" Property="Opacity" Value="0.55"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- SUB-TAB BUTTON -->
        <Style x:Key="SubTabBtn" TargetType="Button">
            <Setter Property="Foreground" Value="#8B949E"/>
            <Setter Property="Background" Value="#161B22"/>
            <Setter Property="FontSize" Value="12.5"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Padding" Value="14,6"/>
            <Setter Property="Margin" Value="0,0,8,0"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="{TemplateBinding Background}"
                                CornerRadius="6" BorderBrush="#30363D" BorderThickness="1"
                                Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Background" Value="#21262D"/>
                                <Setter Property="Foreground" Value="#E6EDF3"/>
                                <Setter TargetName="bd" Property="BorderBrush" Value="#58A6FF"/>
                            </Trigger>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="bd" Property="BorderBrush" Value="#58A6FF"/>
                            </Trigger>
                            <Trigger Property="Tag" Value="Active">
                                <Setter TargetName="bd" Property="Background" Value="#1F6FEB"/>
                                <Setter Property="Foreground" Value="White"/>
                                <Setter TargetName="bd" Property="BorderBrush" Value="#58A6FF"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- DARK COMBOBOX (overrides Aero2 light chrome and popup) -->
        <Style x:Key="DarkComboBox" TargetType="ComboBox">
            <Setter Property="Background" Value="#21262D"/>
            <Setter Property="Foreground" Value="#E6EDF3"/>
            <Setter Property="BorderBrush" Value="#30363D"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="10,4"/>
            <Setter Property="ItemContainerStyle">
                <Setter.Value>
                    <Style TargetType="ComboBoxItem">
                        <Setter Property="Background" Value="#161B22"/>
                        <Setter Property="Foreground" Value="#E6EDF3"/>
                        <Setter Property="Padding" Value="10,6"/>
                        <Style.Triggers>
                            <Trigger Property="IsHighlighted" Value="True">
                                <Setter Property="Background" Value="#1F6FEB"/>
                                <Setter Property="Foreground" Value="White"/>
                            </Trigger>
                        </Style.Triggers>
                    </Style>
                </Setter.Value>
            </Setter>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ComboBox">
                        <Grid>
                            <ToggleButton x:Name="ToggleButton" Focusable="False" ClickMode="Press"
                                          IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
                                <ToggleButton.Template>
                                    <ControlTemplate TargetType="ToggleButton">
                                        <Border x:Name="Border" Background="#21262D" BorderBrush="#30363D" BorderThickness="1" CornerRadius="6">
                                            <Path HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0"
                                                  Fill="#8B949E" Data="M0,0 L4,4 L8,0 Z"/>
                                        </Border>
                                        <ControlTemplate.Triggers>
                                            <Trigger Property="IsMouseOver" Value="True">
                                                <Setter TargetName="Border" Property="BorderBrush" Value="#58A6FF"/>
                                            </Trigger>
                                        </ControlTemplate.Triggers>
                                    </ControlTemplate>
                                </ToggleButton.Template>
                            </ToggleButton>
                            <ContentPresenter IsHitTestVisible="False" Content="{TemplateBinding SelectionBoxItem}"
                                              ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"
                                              Margin="10,0,28,0" VerticalAlignment="Center" HorizontalAlignment="Left"/>
                            <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Slide">
                                <Border MinWidth="{TemplateBinding ActualWidth}" MaxHeight="{TemplateBinding MaxDropDownHeight}"
                                        Background="#161B22" BorderBrush="#30363D" BorderThickness="1" CornerRadius="6" Margin="0,2,0,0">
                                    <ScrollViewer VerticalScrollBarVisibility="Auto">
                                        <ItemsPresenter/>
                                    </ScrollViewer>
                                </Border>
                            </Popup>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

    </Window.Resources>

    <Grid>
        <Grid.ColumnDefinitions>
            <ColumnDefinition Width="235"/>
            <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>

        <!-- ==================== SIDEBAR ==================== -->
        <Border Grid.Column="0" Background="#090D13" BorderBrush="#21262D" BorderThickness="0,0,1,0">
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>

                <!-- Brand Header -->
                <StackPanel Grid.Row="0" Margin="0,22,0,16" HorizontalAlignment="Center">
                    <StackPanel Orientation="Horizontal" HorizontalAlignment="Center">
                        <TextBlock Text="VDOWNS" FontSize="24" FontWeight="Bold" Foreground="#58A6FF" VerticalAlignment="Center"/>
                        <Border Background="#1F2937" CornerRadius="4" Padding="6,2" Margin="8,0,0,0" VerticalAlignment="Center">
                            <TextBlock x:Name="lblVersionBadge" Text="v3" FontSize="10" FontWeight="Bold" Foreground="#22D3EE"/>
                        </Border>
                    </StackPanel>
                    <TextBlock Text="FLUENT SYSTEM ARCHITECT" FontSize="10" FontWeight="Bold" Foreground="#484F58" HorizontalAlignment="Center" Margin="0,3,0,0"/>
                    <Border Height="1" Background="#21262D" Margin="16,14,16,0"/>
                </StackPanel>

                <!-- Navigation Menu -->
                <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                    <StackPanel Margin="4,2,4,0">
                        <Button x:Name="btnMenuInstall" Style="{StaticResource SidebarBtn}" Tag="Active">
                            <StackPanel Orientation="Horizontal">
                                <Viewbox Width="16" Height="16" Margin="0,0,10,0">
                                    <Path Data="M3 4a1 1 0 011-1h4a1 1 0 011 1v4a1 1 0 01-1 1H4a1 1 0 01-1-1V4zm8 0a1 1 0 011-1h4a1 1 0 011 1v4a1 1 0 01-1 1h-4a1 1 0 01-1-1V4zM3 12a1 1 0 011-1h4a1 1 0 011 1v4a1 1 0 01-1 1H4a1 1 0 01-1-1v-4zm8 0a1 1 0 011-1h4a1 1 0 011 1v4a1 1 0 01-1 1h-4a1 1 0 01-1-1v-4z" Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"/>
                                </Viewbox>
                                <TextBlock Text="Applications" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>

                        <Button x:Name="btnMenuTweaks" Style="{StaticResource SidebarBtn}">
                            <StackPanel Orientation="Horizontal">
                                <Viewbox Width="16" Height="16" Margin="0,0,10,0">
                                    <Path Data="M9.13 1.07a1 1 0 00-1.04.14L1.3 7.07A1 1 0 002 8.75h4.25L4.87 14.93a1 1 0 001.7.94l6.79-5.86a1 1 0 00-.7-1.76H8.41l1.38-6.18a1 1 0 00-.66-1z" Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"/>
                                </Viewbox>
                                <TextBlock Text="System Tweaks" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>

                        <Button x:Name="btnMenuConfig" Style="{StaticResource SidebarBtn}">
                            <StackPanel Orientation="Horizontal">
                                <Viewbox Width="16" Height="16" Margin="0,0,10,0">
                                    <Path Data="M8 0a2 2 0 00-2 2v.26A5 5 0 004.26 3.4l-.18-.18a2 2 0 00-2.83 2.83l.18.18A5 5 0 001.26 8H1a2 2 0 00-2 2 2 2 0 002 2h.26a5 5 0 001.14 1.74l-.18.18a2 2 0 002.83 2.83l.18-.18A5 5 0 008 17.74V18a2 2 0 002 2 2 2 0 002-2v-.26a5 5 0 001.74-1.14l.18.18a2 2 0 002.83-2.83l-.18-.18A5 5 0 0017.74 12H18a2 2 0 002-2 2 2 0 00-2-2h-.26a5 5 0 00-1.14-1.74l.18-.18a2 2 0 00-2.83-2.83l-.18.18A5 5 0 0012 2.26V2a2 2 0 00-2-2zm0 6a4 4 0 110 8 4 4 0 010-8z" Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"/>
                                </Viewbox>
                                <TextBlock Text="Features &amp; Maintenance" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>

                        <Button x:Name="btnMenuDebloat" Style="{StaticResource SidebarBtn}">
                            <StackPanel Orientation="Horizontal">
                                <Viewbox Width="16" Height="16" Margin="0,0,10,0">
                                    <Path Data="M8 0c-.8 0-4.5 1.5-7.5 2.5C.2 2.6 0 2.9 0 3.3c0 7.2 4.4 12 8 13.7 3.6-1.7 8-6.5 8-13.7 0-.4-.2-.7-.5-.8C12.5 1.5 8.8 0 8 0zm0 1.5c.6 0 3.8 1.3 6.5 2.2C14.2 8.7 10.7 13 8 14.6 5.3 13 1.8 8.7 1.5 3.7 4.2 2.8 7.4 1.5 8 1.5z" Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"/>
                                </Viewbox>
                                <TextBlock Text="OS Debloater" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>

                        <Button x:Name="btnMenuUpdates" Style="{StaticResource SidebarBtn}">
                            <StackPanel Orientation="Horizontal">
                                <Viewbox Width="16" Height="16" Margin="0,0,10,0">
                                    <Path Data="M8 1.5a6.5 6.5 0 106.18 4.5h-1.57A5 5 0 118 3v2l4-2.5L8 0v1.5z" Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"/>
                                </Viewbox>
                                <TextBlock Text="Repair &amp; Updates" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>

                        <Button x:Name="btnMenuBackup" Style="{StaticResource SidebarBtn}">
                            <StackPanel Orientation="Horizontal">
                                <Viewbox Width="16" Height="16" Margin="0,0,10,0">
                                    <Path Data="M4 4a4 4 0 017.9-1A3.5 3.5 0 0115 6.5a3.5 3.5 0 01-3.5 3.5H4a4 4 0 010-8zm4 1v3.5h2L7.5 11 5 8.5h2V5h1z" Fill="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}"/>
                                </Viewbox>
                                <TextBlock Text="Backup &amp; Deploy" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                    </StackPanel>
                </ScrollViewer>

                <!-- Live Hardware Telemetry Panel -->
                <Border Grid.Row="2" Background="#161B22" CornerRadius="8" BorderBrush="#21262D" BorderThickness="1" Margin="10,4" Padding="10,8">
                    <StackPanel>
                        <Grid Margin="0,0,0,4">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock x:Name="lblOsInfo" Grid.Column="0" Text="Windows 11 x64" Foreground="#8B949E" FontSize="10" FontWeight="SemiBold" TextWrapping="NoWrap" TextTrimming="CharacterEllipsis" Margin="0,0,6,0"/>
                            <TextBlock Grid.Column="1" Text="● LIVE" FontSize="9" FontWeight="Bold" Foreground="#3FB950"/>
                        </Grid>

                        <!-- CPU Load -->
                        <Grid Margin="0,3,0,2">
                            <TextBlock Text="CPU" FontSize="9.5" Foreground="#8B949E"/>
                            <TextBlock x:Name="lblCpuPct" Text="-- %" FontSize="9.5" Foreground="#58A6FF" HorizontalAlignment="Right" FontWeight="SemiBold"/>
                        </Grid>
                        <ProgressBar x:Name="pbCpu" Height="3" Minimum="0" Maximum="100" Value="0" Background="#21262D" Foreground="#58A6FF" BorderThickness="0"/>

                        <!-- RAM Usage -->
                        <Grid Margin="0,3,0,2">
                            <TextBlock Text="Memory" FontSize="9.5" Foreground="#8B949E"/>
                            <TextBlock x:Name="lblRamPct" Text="-- GB" FontSize="9.5" Foreground="#3FB950" HorizontalAlignment="Right" FontWeight="SemiBold"/>
                        </Grid>
                        <ProgressBar x:Name="pbRam" Height="3" Minimum="0" Maximum="100" Value="0" Background="#21262D" Foreground="#3FB950" BorderThickness="0"/>

                        <!-- Disk Space -->
                        <Grid Margin="0,3,0,2">
                            <TextBlock Text="Storage (C:)" FontSize="9.5" Foreground="#8B949E"/>
                            <TextBlock x:Name="lblDiskPct" Text="-- GB" FontSize="9.5" Foreground="#A855F7" HorizontalAlignment="Right" FontWeight="SemiBold"/>
                        </Grid>
                        <ProgressBar x:Name="pbDisk" Height="3" Minimum="0" Maximum="100" Value="0" Background="#21262D" Foreground="#A855F7" BorderThickness="0"/>
                    </StackPanel>
                </Border>

                <!-- Terminate Application -->
                <Button Grid.Row="3" x:Name="btnExit" Style="{StaticResource SidebarBtn}" Margin="8,4,8,10">
                    <StackPanel Orientation="Horizontal">
                        <Viewbox Width="14" Height="14" Margin="0,0,8,0">
                            <Path Data="M3.72 3.72a.75.75 0 011.06 0L8 6.94l3.22-3.22a.75.75 0 111.06 1.06L9.06 8l3.22 3.22a.75.75 0 11-1.06 1.06L8 9.06l-3.22 3.22a.75.75 0 01-1.06-1.06L6.94 8 3.72 4.78a.75.75 0 010-1.06z" Fill="#F85149"/>
                        </Viewbox>
                        <TextBlock Text="Exit VDOWNS" Foreground="#8B949E" FontWeight="SemiBold" FontSize="12.5"/>
                    </StackPanel>
                </Button>
            </Grid>
        </Border>

        <!-- ==================== MAIN CONTENT ==================== -->
        <Grid Grid.Column="1">
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/> <!-- 0: Top Health & Optimization Banner -->
                <RowDefinition Height="*"/>    <!-- 1: Page Views Container -->
                <RowDefinition Height="Auto"/> <!-- 2: Collapsible Console Drawer -->
            </Grid.RowDefinitions>

            <!-- ===== TOP DASHBOARD & PC HEALTH BANNER ===== -->
            <Border Grid.Row="0" Background="#0C1017" BorderBrush="#21262D" BorderThickness="0,0,0,1" Padding="18,8">
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>

                    <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                        <Border Background="#161B22" CornerRadius="6" BorderBrush="#30363D" BorderThickness="1" Padding="10,4" Margin="0,0,10,0">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="🛡️ " FontSize="11" VerticalAlignment="Center"/>
                                <TextBlock Text="PC Health: " FontSize="11.5" Foreground="#8B949E" VerticalAlignment="Center"/>
                                <TextBlock x:Name="lblHealthScore" Text="Analyzing..." FontSize="11.5" FontWeight="Bold" Foreground="#3FB950" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Border>
                        <Button x:Name="btnRefreshHealth" Content="🔄 Refresh" Background="#21262D" Foreground="#8B949E" FontSize="11" FontWeight="SemiBold" Padding="10,4" Style="{StaticResource RoundedBtn}"/>
                    </StackPanel>

                    <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                        <Button x:Name="btnPrimeBoost" Content="⚡ Quick Boost" Background="#238636" Foreground="White" FontSize="12" FontWeight="Bold" Padding="16,6" Style="{StaticResource RoundedBtn}"/>
                    </StackPanel>
                </Grid>
            </Border>

            <!-- ===== PAGE: APPLICATIONS & PACKAGES ===== -->
            <Grid x:Name="pageInstall" Grid.Row="1" Margin="25,16,25,12">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/> <!-- 0: Header -->
                    <RowDefinition Height="Auto"/> <!-- 1: SubTab Switcher -->
                    <RowDefinition Height="*"/>    <!-- 2: View Container -->
                </Grid.RowDefinitions>

                <!-- Header -->
                <StackPanel Grid.Row="0" Margin="0,0,0,10">
                    <TextBlock Text="Applications &amp; Packages" FontSize="20" FontWeight="SemiBold" Foreground="#E6EDF3"/>
                    <TextBlock Text="Curated software catalog, online Winget repository search, and local package manager" Foreground="#8B949E" FontSize="12" Margin="0,3,0,0"/>
                </StackPanel>

                <!-- Sub-Tab Switcher -->
                <StackPanel Grid.Row="1" Orientation="Horizontal" Margin="0,0,0,12">
                    <Button x:Name="btnTabCurated" Content="📦 Curated Catalog" Style="{StaticResource SubTabBtn}" Tag="Active"/>
                    <Button x:Name="btnTabWinget" Content="⚡ Winget Store &amp; Installed" Style="{StaticResource SubTabBtn}"/>
                </StackPanel>

                <!-- Views Container -->
                <Grid Grid.Row="2">
                    <!-- VIEW 1: CURATED CATALOG -->
                    <Grid x:Name="viewCurated">
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/> <!-- Search & Controls -->
                            <RowDefinition Height="Auto"/> <!-- Category Filter Chips -->
                            <RowDefinition Height="*"/>    <!-- Cards Container -->
                            <RowDefinition Height="Auto"/> <!-- Progress Panel -->
                            <RowDefinition Height="Auto"/> <!-- Main Action Buttons -->
                        </Grid.RowDefinitions>

                        <!-- Search and Controls bar -->
                        <Grid Grid.Row="0" Margin="0,0,0,10">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="6"/>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="6"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>

                            <Grid Grid.Column="0">
                                <Border Background="#161B22" CornerRadius="8" BorderBrush="#30363D" BorderThickness="1" Padding="2">
                                    <TextBox x:Name="searchBox" Background="Transparent" Foreground="#E6EDF3"
                                             BorderThickness="0" FontSize="13" Padding="12,7" CaretBrush="#E6EDF3"/>
                                </Border>
                                <TextBlock x:Name="searchPlaceholder" Text="  🔍  Search software packages by name, keyword, or Winget ID..."
                                           Foreground="#484F58" FontSize="12" VerticalAlignment="Center"
                                           Margin="12,0" IsHitTestVisible="False"/>
                            </Grid>

                            <Button x:Name="btnAddCustomApp" Grid.Column="2" Content="➕ Add App"
                                    Background="#1F6FEB" Foreground="White" FontSize="12" FontWeight="SemiBold" Padding="14,7" Style="{StaticResource RoundedBtn}"/>
                            <Button x:Name="btnAppSelectAll" Grid.Column="4" Content="Select All"
                                    Background="#21262D" Foreground="#E6EDF3" FontSize="12" Padding="14,7" Style="{StaticResource RoundedBtn}"/>
                            <Button x:Name="btnAppDeselectAll" Grid.Column="6" Content="Deselect All"
                                    Background="#21262D" Foreground="#E6EDF3" FontSize="12" Padding="14,7" Style="{StaticResource RoundedBtn}"/>
                        </Grid>

                        <!-- Category Filter Chips -->
                        <ScrollViewer Grid.Row="1" HorizontalScrollBarVisibility="Auto" VerticalScrollBarVisibility="Disabled" Margin="0,0,0,10">
                            <StackPanel x:Name="filterChipsPanel" Orientation="Horizontal"/>
                        </ScrollViewer>

                        <!-- App Cards View -->
                        <ScrollViewer Grid.Row="2" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                            <StackPanel x:Name="appContainer"/>
                        </ScrollViewer>

                        <!-- Progress Panel -->
                        <Border x:Name="progressPanel" Grid.Row="3" Visibility="Collapsed"
                                Background="#161B22" CornerRadius="8" Padding="12" Margin="0,10,0,0"
                                BorderBrush="#30363D" BorderThickness="1">
                            <StackPanel>
                                <TextBlock x:Name="progressText" Text="" Foreground="#E6EDF3" FontSize="13" FontWeight="SemiBold" Margin="0,0,0,6"/>
                                <ProgressBar x:Name="progressBar" Height="6" Minimum="0" Maximum="100" Value="0"
                                             Foreground="#58A6FF" Background="#21262D" BorderThickness="0"/>
                            </StackPanel>
                        </Border>

                        <!-- Batch Action Buttons -->
                        <Grid Grid.Row="4" Margin="0,10,0,0">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="12"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Button x:Name="btnInstall" Grid.Column="0" Content="Install Selected"
                                    Background="#238636" FontSize="14" Padding="0,11" Style="{StaticResource RoundedBtn}"/>
                            <Button x:Name="btnUninstall" Grid.Column="2" Content="Uninstall Selected"
                                    Background="#DA3633" FontSize="14" Padding="0,11" Style="{StaticResource RoundedBtn}"/>
                        </Grid>
                    </Grid>

                    <!-- VIEW 2: WINGET STORE & INSTALLED -->
                    <Grid x:Name="viewWinget" Visibility="Collapsed">
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="*"/>
                            <RowDefinition Height="Auto"/>
                        </Grid.RowDefinitions>

                        <!-- Controls & Search Bar -->
                        <Grid Grid.Row="0" Margin="0,0,0,10">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="6"/>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="6"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>

                            <Grid Grid.Column="0">
                                <Border Background="#161B22" CornerRadius="8" BorderBrush="#30363D" BorderThickness="1" Padding="2">
                                    <TextBox x:Name="wingetSearchBox" Background="Transparent" Foreground="#E6EDF3"
                                             BorderThickness="0" FontSize="13" Padding="12,7" CaretBrush="#E6EDF3"/>
                                </Border>
                                <TextBlock x:Name="wingetSearchPlaceholder" Text="  🔍  Search thousands of packages on Microsoft Winget repo..."
                                           Foreground="#484F58" FontSize="12" VerticalAlignment="Center"
                                           Margin="12,0" IsHitTestVisible="False"/>
                            </Grid>

                            <Button x:Name="btnWingetSearch" Grid.Column="2" Content="Search Online"
                                    Background="#1F6FEB" Foreground="White" FontSize="12" Padding="14,7" Style="{StaticResource RoundedBtn}"/>
                            <Button x:Name="btnScanWingetInstalled" Grid.Column="4" Content="Scan Installed"
                                    Background="#21262D" Foreground="#E6EDF3" FontSize="12" Padding="14,7" Style="{StaticResource RoundedBtn}"/>
                            <Button x:Name="btnWingetUpgradeAll" Grid.Column="6" Content="Upgrade All"
                                    Background="#238636" Foreground="White" FontSize="12" Padding="14,7" Style="{StaticResource RoundedBtn}"/>
                        </Grid>

                        <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                            <StackPanel x:Name="wingetResultsContainer"/>
                        </ScrollViewer>

                        <Border x:Name="wingetProgressPanel" Grid.Row="2" Visibility="Collapsed"
                                Background="#161B22" CornerRadius="8" Padding="12" Margin="0,10,0,0"
                                BorderBrush="#30363D" BorderThickness="1">
                            <StackPanel>
                                <TextBlock x:Name="wingetProgressText" Text="Loading Winget Data..." Foreground="#E6EDF3" FontSize="13" FontWeight="SemiBold" Margin="0,0,0,6"/>
                                <ProgressBar Height="6" IsIndeterminate="True"
                                             Foreground="#58A6FF" Background="#21262D" BorderThickness="0"/>
                            </StackPanel>
                        </Border>
                    </Grid>
                </Grid>
            </Grid>

            <!-- ===== PAGE: SYSTEM TWEAKS ===== -->
            <Grid x:Name="pageTweaks" Grid.Row="1" Margin="25,16,25,12" Visibility="Collapsed">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                    <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>

                <StackPanel Grid.Row="0" Margin="0,0,0,10">
                    <TextBlock Text="System Tweaks" FontSize="20" FontWeight="SemiBold" Foreground="#E6EDF3"/>
                    <TextBlock Text="Safe, reversible performance, privacy, and interface optimizations for Windows 10 and 11" Foreground="#8B949E" FontSize="12" Margin="0,3,0,0"/>
                </StackPanel>

                <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                    <WrapPanel x:Name="tweakContainer"/>
                </ScrollViewer>

                <Grid Grid.Row="2" Margin="0,10,0,0">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="12"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <Button x:Name="btnApplyTweaks" Grid.Column="0" Content="Apply Selected Tweaks"
                            Background="#238636" FontSize="14" Padding="0,11" Style="{StaticResource RoundedBtn}"/>
                    <Button x:Name="btnRevertTweaks" Grid.Column="2" Content="Revert Selected Tweaks"
                            Background="#DA3633" FontSize="14" Padding="0,11" Style="{StaticResource RoundedBtn}"/>
                </Grid>
            </Grid>

            <!-- ===== PAGE: FEATURES & CONFIG ===== -->
            <Grid x:Name="pageConfig" Grid.Row="1" Margin="25,16,25,12" Visibility="Collapsed">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                    <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>

                <StackPanel Grid.Row="0" Margin="0,0,0,10">
                    <TextBlock Text="Windows Features &amp; Maintenance" FontSize="20" FontWeight="SemiBold" Foreground="#E6EDF3"/>
                    <TextBlock Text="Enable optional Windows subsystems and optimize background startup programs" Foreground="#8B949E" FontSize="12" Margin="0,3,0,0"/>
                </StackPanel>

                <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                    <StackPanel>
                        <StackPanel x:Name="featureContainer"/>

                        <!-- Windows Startup Programs Optimizer -->
                        <Border Background="#161B22" CornerRadius="8" BorderBrush="#30363D" BorderThickness="1" Padding="16" Margin="0,14,0,0">
                            <StackPanel>
                                <Grid Margin="0,0,0,8">
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="Auto"/>
                                    </Grid.ColumnDefinitions>
                                    <TextBlock Grid.Column="0" Text="Windows Startup Programs" FontSize="15" FontWeight="SemiBold" Foreground="#A855F7" VerticalAlignment="Center"/>
                                    <Button x:Name="btnScanStartup" Grid.Column="1" Content="🔄 Scan Startup Items" Background="#21262D" Foreground="#E6EDF3" FontSize="11" FontWeight="SemiBold" Padding="12,4" Style="{StaticResource RoundedBtn}"/>
                                </Grid>
                                <TextBlock Text="Manage background applications that launch automatically when Windows boots." Foreground="#8B949E" FontSize="11.5" Margin="0,0,0,10"/>
                                <ScrollViewer MaxHeight="220" VerticalScrollBarVisibility="Auto" Margin="0,0,0,10">
                                    <StackPanel x:Name="startupContainer"/>
                                </ScrollViewer>
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="10"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>
                                    <Button x:Name="btnDisableStartup" Grid.Column="0" Content="Disable Selected Items" Background="#DA3633" FontSize="12" Padding="0,8" Style="{StaticResource RoundedBtn}"/>
                                    <Button x:Name="btnEnableStartup" Grid.Column="2" Content="Re-enable Selected Items" Background="#238636" FontSize="12" Padding="0,8" Style="{StaticResource RoundedBtn}"/>
                                </Grid>
                            </StackPanel>
                        </Border>
                    </StackPanel>
                </ScrollViewer>

                <Grid Grid.Row="2" Margin="0,10,0,0">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="12"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <Button x:Name="btnInstallFeatures" Grid.Column="0" Content="Enable Selected Features"
                            Background="#238636" FontSize="14" Padding="0,11" Style="{StaticResource RoundedBtn}"/>
                    <Button x:Name="btnDeepClean" Grid.Column="2" Content="Clean System Junk"
                            Background="#58A6FF" FontSize="14" Padding="0,11" Style="{StaticResource RoundedBtn}"/>
                </Grid>
            </Grid>

            <!-- ===== PAGE: DEBLOATER ===== -->
            <Grid x:Name="pageDebloat" Grid.Row="1" Margin="25,16,25,12" Visibility="Collapsed">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                    <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>

                <StackPanel Grid.Row="0" Margin="0,0,0,10">
                    <TextBlock Text="Windows Debloater" FontSize="20" FontWeight="SemiBold" Foreground="#E6EDF3"/>
                    <TextBlock Text="Safely remove pre-installed Windows UWP apps and telemetry packages to free RAM" Foreground="#8B949E" FontSize="12" Margin="0,3,0,0"/>
                    <CheckBox x:Name="chkDebloatProvisioned" Margin="0,8,0,0" Foreground="#E6EDF3" FontSize="12"
                              Content="Also remove for new user accounts (provisioned packages - prevents the apps from coming back for new users)"/>
                </StackPanel>

                <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                    <WrapPanel x:Name="debloatContainer"/>
                </ScrollViewer>

                <Grid Grid.Row="2" Margin="0,10,0,0">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="12"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <Grid Grid.Column="0">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="8"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <Button x:Name="btnDebloatSelectAll" Grid.Column="0" Content="Select Recommended"
                                Background="#21262D" FontSize="13.5" Padding="0,11" Style="{StaticResource RoundedBtn}"/>
                        <Button x:Name="btnDebloatClear" Grid.Column="2" Content="Clear Selection"
                                Background="#21262D" FontSize="13.5" Padding="0,11" Style="{StaticResource RoundedBtn}"/>
                    </Grid>
                    <Button x:Name="btnRemoveBloat" Grid.Column="2" Content="Remove Selected Bloat"
                            Background="#DA3633" FontSize="13.5" Padding="0,11" Style="{StaticResource RoundedBtn}"/>
                </Grid>
            </Grid>

            <!-- ===== PAGE: UPDATES & REPAIR ===== -->
            <Grid x:Name="pageUpdates" Grid.Row="1" Margin="25,16,25,12" Visibility="Collapsed">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                </Grid.RowDefinitions>

                <StackPanel Grid.Row="0" Margin="0,0,0,10">
                    <TextBlock Text="Update &amp; System Repair Center" FontSize="20" FontWeight="SemiBold" Foreground="#E6EDF3"/>
                    <TextBlock Text="Update software, scan and repair Windows image corruptions, and reset network stack" Foreground="#8B949E" FontSize="12" Margin="0,3,0,0"/>
                </StackPanel>

                <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                    <StackPanel>
                        <!-- Update Cards -->
                        <Border Background="#161B22" CornerRadius="8" BorderBrush="#30363D" BorderThickness="1" Padding="16" Margin="0,0,0,12">
                            <StackPanel>
                                <TextBlock Text="Update Modules" FontSize="15" FontWeight="SemiBold" Foreground="#58A6FF" Margin="0,0,0,10"/>
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="10"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>
                                    <Grid.RowDefinitions>
                                        <RowDefinition Height="Auto"/>
                                        <RowDefinition Height="8"/>
                                        <RowDefinition Height="Auto"/>
                                    </Grid.RowDefinitions>
                                    <Button x:Name="btnUpdateApps" Grid.Row="0" Grid.Column="0" Content="Update All Apps (Winget)" Background="#238636" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                    <Button x:Name="btnUpdateWindows" Grid.Row="0" Grid.Column="2" Content="Update Windows (OS)" Background="#21262D" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                    <Button x:Name="btnUpdateDrivers" Grid.Row="2" Grid.Column="0" Content="Update Drivers Only" Background="#21262D" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                    <Button x:Name="btnUpdateStore" Grid.Row="2" Grid.Column="2" Content="Update Store Apps" Background="#21262D" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                </Grid>
                                <Grid Margin="0,8,0,0">
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="10"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>
                                    <Button x:Name="btnPauseUpdates" Grid.Column="0" Content="Pause Updates (35 Days)" Background="#D29922" Foreground="Black" FontWeight="SemiBold" FontSize="12" Padding="0,9" Style="{StaticResource RoundedBtn}"/>
                                    <Button x:Name="btnResumeUpdates" Grid.Column="2" Content="Resume Automatic Updates" Background="#21262D" FontSize="12" Padding="0,9" Style="{StaticResource RoundedBtn}"/>
                                </Grid>
                            </StackPanel>
                        </Border>

                        <!-- Repair Cards -->
                        <Border Background="#161B22" CornerRadius="8" BorderBrush="#30363D" BorderThickness="1" Padding="16">
                            <StackPanel>
                                <TextBlock Text="System Repair &amp; Diagnostics" FontSize="15" FontWeight="SemiBold" Foreground="#A855F7" Margin="0,0,0,10"/>
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="10"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>
                                    <Grid.RowDefinitions>
                                        <RowDefinition Height="Auto"/>
                                        <RowDefinition Height="8"/>
                                        <RowDefinition Height="Auto"/>
                                    </Grid.RowDefinitions>
                                    <Button x:Name="btnRepairSfc" Grid.Row="0" Grid.Column="0" Content="Scan System Integrity (SFC)" Background="#21262D" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                    <Button x:Name="btnRepairDism" Grid.Row="0" Grid.Column="2" Content="Repair Windows Image (DISM)" Background="#21262D" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                    <Button x:Name="btnResetNetwork" Grid.Row="2" Grid.Column="0" Content="Reset Network Stack" Background="#21262D" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                    <Button x:Name="btnFixUpdates" Grid.Row="2" Grid.Column="2" Content="Purge Update Cache" Background="#DA3633" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                </Grid>
                            </StackPanel>
                        </Border>

                        <!-- DNS Optimizer & Latency Benchmark -->
                        <Border Background="#161B22" CornerRadius="8" BorderBrush="#30363D" BorderThickness="1" Padding="16" Margin="0,12,0,0">
                            <StackPanel>
                                <Grid Margin="0,0,0,8">
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="Auto"/>
                                    </Grid.ColumnDefinitions>
                                    <TextBlock Grid.Column="0" Text="DNS Optimizer &amp; Latency Benchmark" FontSize="15" FontWeight="SemiBold" Foreground="#22D3EE" VerticalAlignment="Center"/>
                                    <TextBlock x:Name="lblActiveDnsAdapter" Grid.Column="1" Text="Active Adapter: Detecting..." Foreground="#8B949E" FontSize="11" VerticalAlignment="Center" Margin="8,0,0,0"/>
                                </Grid>
                                <TextBlock Text="Switch your DNS provider to reduce latency and eliminate tracking." Foreground="#8B949E" FontSize="11.5" Margin="0,0,0,10"/>
                                <Grid Margin="0,0,0,10">
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="10"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>
                                    <ComboBox x:Name="cbDnsProvider" Grid.Column="0" Height="34" FontSize="12.5" VerticalContentAlignment="Center" Style="{StaticResource DarkComboBox}"/>
                                    <Button x:Name="btnApplyDns" Grid.Column="2" Content="Apply DNS Provider" Background="#238636" FontSize="12.5" Padding="0,9" Style="{StaticResource RoundedBtn}"/>
                                </Grid>
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="10"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>
                                    <Button x:Name="btnPingDns" Grid.Column="0" Content="⚡ Benchmark DNS Latencies" Background="#1F6FEB" FontSize="12" Padding="0,9" Style="{StaticResource RoundedBtn}"/>
                                    <Button x:Name="btnResetDns" Grid.Column="2" Content="Reset to Default (DHCP)" Background="#21262D" FontSize="12" Padding="0,9" Style="{StaticResource RoundedBtn}"/>
                                </Grid>
                            </StackPanel>
                        </Border>
                    </StackPanel>
                </ScrollViewer>
            </Grid>

            <!-- ===== PAGE: BACKUP & RESTORE ===== -->
            <Grid x:Name="pageBackup" Grid.Row="1" Margin="25,16,25,12" Visibility="Collapsed">
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                </Grid.RowDefinitions>

                <StackPanel Grid.Row="0" Margin="0,0,0,10">
                    <TextBlock Text="Backup &amp; Deployment Center" FontSize="20" FontWeight="SemiBold" Foreground="#E6EDF3"/>
                    <TextBlock Text="Export configurations, generate unattended bare-metal deployment scripts, and archive developer environments" Foreground="#8B949E" FontSize="12" Margin="0,3,0,0"/>
                </StackPanel>

                <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto">
                    <StackPanel>
                        <!-- SECTION 1: SYSTEM PROFILE BACKUP -->
                        <Border Background="#161B22" CornerRadius="8" BorderBrush="#30363D" BorderThickness="1" Padding="16" Margin="0,0,0,12">
                            <StackPanel>
                                <TextBlock Text="1. VDOWNS System Profile &amp; Unattended Script" FontSize="15" FontWeight="SemiBold" Foreground="#58A6FF" Margin="0,0,0,4"/>
                                <TextBlock Text="Export selected apps, tweaks, and debloat settings, or generate a standalone provisioning script." Foreground="#8B949E" FontSize="11.5" TextWrapping="Wrap" Margin="0,0,0,12"/>
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="10"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>
                                    <Button x:Name="btnExportProfile" Grid.Column="0" Content="Export Profile (.vdowns)" Background="#58A6FF" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                    <Button x:Name="btnImportProfile" Grid.Column="2" Content="Import Profile &amp; Apply" Background="#238636" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                </Grid>
                                <Button x:Name="btnExportUnattendedScript" Margin="0,8,0,0" Content="⚡ Generate Unattended Setup Script (.ps1)" Background="#1F6FEB" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                            </StackPanel>
                        </Border>

                        <!-- SECTION 2: APPDATA CONFIG BACKUP -->
                        <Border Background="#161B22" CornerRadius="8" BorderBrush="#30363D" BorderThickness="1" Padding="16" Margin="0,0,0,12">
                            <StackPanel>
                                <TextBlock Text="2. Developer Environment &amp; AppData Snapshot (.zip)" FontSize="15" FontWeight="SemiBold" Foreground="#A855F7" Margin="0,0,0,4"/>
                                <TextBlock Text="Archive developer configurations (VS Code, Cursor, Git, Terminal, SSH) into a portable compressed archive." Foreground="#8B949E" FontSize="11.5" TextWrapping="Wrap" Margin="0,0,0,12"/>
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="10"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>
                                    <Button x:Name="btnBackupConfig" Grid.Column="0" Content="Create Developer Backup (.zip)" Background="#8957E5" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                    <Button x:Name="btnRestoreConfig" Grid.Column="2" Content="Restore Developer Backup (.zip)" Background="#D29922" Foreground="Black" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                </Grid>
                            </StackPanel>
                        </Border>

                        <!-- SECTION 3: WINGET BUNDLE BACKUP -->
                        <Border Background="#161B22" CornerRadius="8" BorderBrush="#30363D" BorderThickness="1" Padding="16">
                            <StackPanel>
                                <TextBlock Text="3. Winget Installed Packages List" FontSize="15" FontWeight="SemiBold" Foreground="#22D3EE" Margin="0,0,0,4"/>
                                <TextBlock Text="Export installed applications via native Winget manifest, or restore missing packages on clean installations." Foreground="#8B949E" FontSize="11.5" TextWrapping="Wrap" Margin="0,0,0,12"/>
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="10"/>
                                        <ColumnDefinition Width="*"/>
                                    </Grid.ColumnDefinitions>
                                    <Button x:Name="btnWingetExport" Grid.Column="0" Content="Export Winget Manifest" Background="#21262D" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                    <Button x:Name="btnWingetImport" Grid.Column="2" Content="Import Winget Manifest" Background="#21262D" FontSize="12.5" Padding="0,10" Style="{StaticResource RoundedBtn}"/>
                                </Grid>
                            </StackPanel>
                        </Border>
                    </StackPanel>
                </ScrollViewer>
            </Grid>

            <!-- ===== COLLAPSIBLE LIVE LOG PANEL ===== -->
            <Border Grid.Row="2" Background="#0D1117" BorderBrush="#21262D" BorderThickness="0,1,0,0">
                <Grid x:Name="logPanelGrid" Height="32">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <Grid Grid.Row="0" Margin="14,4,14,4">
                        <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                            <TextBlock Text="ACTIVITY CONSOLE" Foreground="#8B949E" FontSize="10" FontWeight="Bold"/>
                            <Border Background="#161B22" CornerRadius="4" Padding="6,1" Margin="8,0,0,0">
                                <TextBlock x:Name="lblLogCount" Text="READY" Foreground="#58A6FF" FontSize="9" FontWeight="SemiBold"/>
                            </Border>
                        </StackPanel>

                        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                            <Button x:Name="btnCopyLog" Content="📋 Copy" Background="Transparent" Foreground="#8B949E" FontSize="11" Padding="8,3" Style="{StaticResource RoundedBtn}" Margin="0,0,6,0"/>
                            <Button x:Name="btnClearLog" Content="🧹 Clear" Background="Transparent" Foreground="#8B949E" FontSize="11" Padding="8,3" Style="{StaticResource RoundedBtn}" Margin="0,0,6,0"/>
                            <Button x:Name="btnToggleLog" Content="▲ Expand" Background="#161B22" Foreground="#C9D1D9" FontSize="10.5" FontWeight="SemiBold" Padding="10,3" Style="{StaticResource RoundedBtn}"/>
                        </StackPanel>
                    </Grid>

                    <TextBox x:Name="logBox" Grid.Row="1" IsReadOnly="True" TextWrapping="Wrap"
                             VerticalScrollBarVisibility="Auto" Background="#090D13" Foreground="#8B949E"
                             FontFamily="Consolas" FontSize="11" BorderThickness="0" Padding="14,4"
                             AcceptsReturn="True" Visibility="Collapsed"/>
                </Grid>
            </Border>
        </Grid>
    </Grid>
</Window>
'@

# =============================================================================
# 4. PARSE XAML AND FIND ELEMENTS
# =============================================================================
$reader = [System.Xml.XmlNodeReader]::new($xaml)
$window = [System.Windows.Markup.XamlReader]::Load($reader)
$window.Title = "VDOWNS PRIME v$($script:VdownsVersion) | Fluent System Architect"

# Every x:Name becomes a script-scope variable ($btnInstall, $logBox, ...) and an entry in
# $script:Controls. Event handlers run in this scope, so nothing needs to be global.
$script:Controls = @{}
$nsmgr = New-Object System.Xml.XmlNamespaceManager($xaml.NameTable)
$nsmgr.AddNamespace('x', 'http://schemas.microsoft.com/winfx/2006/xaml')
foreach ($node in $xaml.SelectNodes('//*[@x:Name]', $nsmgr)) {
    $elName = $node.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
    $el = if ($elName) { $window.FindName($elName) }
    if ($el) {
        Set-Variable -Name $elName -Value $el -Scope Script -Force
        $script:Controls[$elName] = $el
    }
}

function Get-UIElement {
    param([string]$Name)
    if ($script:Controls.ContainsKey($Name)) { return $script:Controls[$Name] }
    return $window.FindName($Name)
}

if ($lblVersionBadge) { $lblVersionBadge.Text = "v$($script:VdownsVersion)" }

# Brushes: one frozen instance per colour, shared by every card and dialog
$converter = New-Object System.Windows.Media.BrushConverter
$script:BrushCache = @{}
function Get-VdBrush([string]$Hex) {
    if (-not $script:BrushCache.ContainsKey($Hex)) {
        $b = $converter.ConvertFrom($Hex)
        if ($b.CanFreeze) { $b.Freeze() }
        $script:BrushCache[$Hex] = $b
    }
    $script:BrushCache[$Hex]
}
$accentBrush  = Get-VdBrush "#58A6FF"
$successBrush = Get-VdBrush "#3FB950"
$dangerBrush  = Get-VdBrush "#F85149"
$textBrush    = Get-VdBrush "#E6EDF3"
$textDimBrush = Get-VdBrush "#8B949E"
$surfaceBrush = Get-VdBrush "#161B22"
$borderBrush  = Get-VdBrush "#30363D"
$hoverBrush   = Get-VdBrush "#1F2937"
# =============================================================================
# 5. DATA STORES AND HELPER FUNCTIONS
# =============================================================================
$script:DefaultAppsJson = @'
{
  "Internet & Comms": [
    { "Name": "Brave", "Id": "Brave.Brave", "Desc": "Privacy focused browser", "Url": "https://brave.com" },
    { "Name": "Chrome", "Id": "Google.Chrome", "Desc": "Standard web browser", "Url": "https://google.com/chrome" },
    { "Name": "Firefox", "Id": "Mozilla.Firefox", "Desc": "Open source browser", "Url": "https://mozilla.org/firefox" },
    { "Name": "LibreWolf", "Id": "LibreWolf.LibreWolf", "Desc": "Hardened Firefox Fork", "Url": "https://librewolf.net" },
    { "Name": "Tor Browser", "Id": "TorProject.TorBrowser", "Desc": "Anonymous browsing", "Url": "https://torproject.org" },
    { "Name": "Opera GX", "Id": "Opera.OperaGX", "Desc": "Gaming Browser", "Url": "https://opera.com/gx" },
    { "Name": "Cloudflare Warp", "Id": "Cloudflare.Warp", "Desc": "VPN and DNS Utility", "Url": "https://1.1.1.1" },
    { "Name": "Proton VPN", "Id": "Proton.ProtonVPN", "Desc": "Secure VPN Service", "Url": "https://protonvpn.com" },
    { "Name": "WhatsApp", "Id": "9NKSQGP7F2NH", "Desc": "Messaging App (Microsoft Store)", "Url": "https://whatsapp.com", "Source": "msstore" },
    { "Name": "Telegram", "Id": "Telegram.TelegramDesktop", "Desc": "Fast & Secure Messaging", "Url": "https://desktop.telegram.org" },
    { "Name": "Discord", "Id": "Discord.Discord", "Desc": "Voice & Text Chat", "Url": "https://discord.com" },
    { "Name": "Signal", "Id": "OpenWhisperSystems.Signal", "Desc": "Encrypted Messenger", "Url": "https://signal.org" },
    { "Name": "Zoom", "Id": "Zoom.Zoom", "Desc": "Video Conferencing", "Url": "https://zoom.us" },
    { "Name": "LocalSend", "Id": "LocalSend.LocalSend", "Desc": "AirDrop alternative", "Url": "https://localsend.org" },
    { "Name": "Free Download Mgr", "Id": "SoftDeluxe.FreeDownloadManager", "Desc": "Fast download manager", "Url": "https://freedownloadmanager.org" },
    { "Name": "qBittorrent", "Id": "qBittorrent.qBittorrent", "Desc": "Open Source Torrent Client", "Url": "https://qbittorrent.org" }
  ],
  "Development": [
    { "Name": "VS Code", "Id": "Microsoft.VisualStudioCode", "Desc": "Code Editor by Microsoft", "Url": "https://code.visualstudio.com" },
    { "Name": "Visual Studio 2022", "Id": "Microsoft.VisualStudio.2022.Community", "Desc": "Full IDE (.NET/C++)", "Url": "https://visualstudio.microsoft.com" },
    { "Name": "Cursor AI", "Id": "Anysphere.Cursor", "Desc": "AI-powered Code Editor", "Url": "https://cursor.com" },
    { "Name": "Sublime Text", "Id": "SublimeHQ.SublimeText.4", "Desc": "Fast Text Editor", "Url": "https://sublimetext.com" },
    { "Name": "Notepad++", "Id": "Notepad++.Notepad++", "Desc": "Lightweight Text Editor", "Url": "https://notepad-plus-plus.org" },
    { "Name": "Git", "Id": "Git.Git", "Desc": "Version Control System", "Url": "https://git-scm.com" },
    { "Name": "GitHub Desktop", "Id": "GitHub.GitHubDesktop", "Desc": "GUI for Git", "Url": "https://desktop.github.com" },
    { "Name": "Node.js LTS", "Id": "OpenJS.NodeJS.LTS", "Desc": "JavaScript Runtime", "Url": "https://nodejs.org" },
    { "Name": "Python 3.13", "Id": "Python.Python.3.13", "Desc": "Python Programming Language", "Url": "https://python.org" },
    { "Name": "GoLang", "Id": "GoLang.Go", "Desc": "Go Programming Language", "Url": "https://go.dev" },
    { "Name": "Rust", "Id": "Rustlang.Rustup", "Desc": "Rust Toolchain", "Url": "https://rust-lang.org" },
    { "Name": "Docker Desktop", "Id": "Docker.DockerDesktop", "Desc": "Container Platform", "Url": "https://docker.com" },
    { "Name": "PowerShell 7", "Id": "Microsoft.PowerShell", "Desc": "Cross-platform PowerShell", "Url": "https://github.com/PowerShell/PowerShell" },
    { "Name": "Oh My Posh", "Id": "JanDeDobbeleer.OhMyPosh", "Desc": "Terminal Theme Engine", "Url": "https://ohmyposh.dev" },
    { "Name": "JetBrainsMono Nerd Font", "Id": "DEVCOM.JetBrainsMonoNerdFont", "Desc": "Icons for Terminal", "Url": "https://nerdfonts.com" },
    { "Name": "Postman", "Id": "Postman.Postman", "Desc": "API Testing Tool", "Url": "https://postman.com" }
  ],
  "Office & Productivity": [
    { "Name": "LibreOffice", "Id": "TheDocumentFoundation.LibreOffice", "Desc": "Free Office Suite", "Url": "https://libreoffice.org" },
    { "Name": "OnlyOffice", "Id": "ONLYOFFICE.DesktopEditors", "Desc": "Clean Office Alternative", "Url": "https://onlyoffice.com" },
    { "Name": "Adobe Acrobat Reader", "Id": "Adobe.Acrobat.Reader.64-bit", "Desc": "PDF Viewer", "Url": "https://get.adobe.com/reader" },
    { "Name": "SumatraPDF", "Id": "SumatraPDF.SumatraPDF", "Desc": "Fast PDF Reader", "Url": "https://sumatrapdfreader.org" },
    { "Name": "Notion", "Id": "Notion.Notion", "Desc": "Notes & Workspace", "Url": "https://notion.so" },
    { "Name": "Obsidian", "Id": "Obsidian.Obsidian", "Desc": "Knowledge Base (Markdown)", "Url": "https://obsidian.md" },
    { "Name": "AnyDesk", "Id": "AnyDesk.AnyDesk", "Desc": "Remote Desktop", "Url": "https://anydesk.com" },
    { "Name": "TeamViewer", "Id": "TeamViewer.TeamViewer", "Desc": "Remote Support", "Url": "https://teamviewer.com" }
  ],
  "Creativity & Design": [
    { "Name": "GIMP", "Id": "GIMP.GIMP.3", "Desc": "Free Photoshop Alternative (v3)", "Url": "https://gimp.org" },
    { "Name": "Paint.NET", "Id": "dotPDN.PaintDotNet", "Desc": "Simple Image Editor", "Url": "https://getpaint.net" },
    { "Name": "Inkscape", "Id": "Inkscape.Inkscape", "Desc": "Vector Graphics Editor", "Url": "https://inkscape.org" },
    { "Name": "Blender", "Id": "BlenderFoundation.Blender", "Desc": "3D Modeling Suite", "Url": "https://blender.org" },
    { "Name": "Figma", "Id": "Figma.Figma", "Desc": "UI/UX Design Tool", "Url": "https://figma.com" },
    { "Name": "Krita", "Id": "KDE.Krita", "Desc": "Digital Painting", "Url": "https://krita.org" },
    { "Name": "HandBrake", "Id": "HandBrake.HandBrake", "Desc": "Video Transcoder", "Url": "https://handbrake.fr" }
  ],
  "Utilities & Tools": [
    { "Name": "PowerToys", "Id": "Microsoft.PowerToys", "Desc": "Essential Windows Utilities", "Url": "https://github.com/microsoft/PowerToys" },
    { "Name": "7-Zip", "Id": "7zip.7zip", "Desc": "Classic Archive tool", "Url": "https://7-zip.org" },
    { "Name": "WinRAR", "Id": "RARLab.WinRAR", "Desc": "Popular Archive Manager", "Url": "https://rarlab.com" },
    { "Name": "NanaZip", "Id": "M2Team.NanaZip", "Desc": "Modern 7-Zip for Win11", "Url": "https://github.com/M2Team/NanaZip" },
    { "Name": "Rufus", "Id": "Rufus.Rufus", "Desc": "Bootable USB tool", "Url": "https://rufus.ie" },
    { "Name": "Ventoy", "Id": "Ventoy.Ventoy", "Desc": "Multi-boot USB Creator", "Url": "https://ventoy.net" },
    { "Name": "CPU-Z", "Id": "CPUID.CPU-Z", "Desc": "Hardware info", "Url": "https://cpuid.com/softwares/cpu-z.html" },
    { "Name": "GPU-Z", "Id": "TechPowerUp.GPU-Z", "Desc": "Graphics Card Info", "Url": "https://techpowerup.com/gpuz" },
    { "Name": "CrystalDiskMark", "Id": "CrystalDewWorld.CrystalDiskMark", "Desc": "Disk Benchmark", "Url": "https://crystalmark.info" },
    { "Name": "Files App", "Id": "FilesCommunity.Files", "Desc": "Modern File Explorer Alternative", "Url": "https://files.community" },
    { "Name": "ModernFlyouts", "Id": "ModernFlyouts.ModernFlyouts", "Desc": "Better Volume/Brightness UI", "Url": "https://github.com/ModernFlyouts-Community/ModernFlyouts" },
    { "Name": "Ditto", "Id": "Ditto.Ditto", "Desc": "Advanced Clipboard Manager", "Url": "https://ditto-cp.sourceforge.io" },
    { "Name": "Rainmeter", "Id": "Rainmeter.Rainmeter", "Desc": "Desktop Customization Tool", "Url": "https://rainmeter.net" },
    { "Name": "Lively Wallpaper", "Id": "rocksdanister.LivelyWallpaper", "Desc": "Free & open source live wallpapers", "Url": "https://rocksdanister.github.io/lively" },
    { "Name": "TeraCopy", "Id": "CodeSector.TeraCopy", "Desc": "Faster File Copying", "Url": "https://codesector.com/teracopy" },
    { "Name": "Everything", "Id": "voidtools.Everything", "Desc": "Instant File Search", "Url": "https://voidtools.com" },
    { "Name": "WizTree", "Id": "AntibodySoftware.WizTree", "Desc": "Disk Space Analyzer", "Url": "https://diskanalyzer.com" },
    { "Name": "BleachBit", "Id": "BleachBit.BleachBit", "Desc": "System Cleaner", "Url": "https://bleachbit.org" },
    { "Name": "Revo Uninstaller", "Id": "RevoUninstaller.RevoUninstaller", "Desc": "Deep Uninstall Tool", "Url": "https://revouninstaller.com" },
    { "Name": "Bitwarden", "Id": "Bitwarden.Bitwarden", "Desc": "Password Manager", "Url": "https://bitwarden.com" },
    { "Name": "KeePassXC", "Id": "KeePassXCTeam.KeePassXC", "Desc": "Offline Password Manager", "Url": "https://keepassxc.org" },
    { "Name": "HWiNFO", "Id": "REALiX.HWiNFO", "Desc": "Hardware Monitoring", "Url": "https://hwinfo.com" },
    { "Name": "Process Explorer", "Id": "Microsoft.Sysinternals.ProcessExplorer", "Desc": "Advanced Task Manager", "Url": "https://learn.microsoft.com/sysinternals/downloads/process-explorer" },
    { "Name": "ShareX", "Id": "ShareX.ShareX", "Desc": "Screenshot and Recording Tool", "Url": "https://getsharex.com" },
    { "Name": "UniGetUI", "Id": "Devolutions.UniGetUI", "Desc": "GUI for Winget", "Url": "https://github.com/Devolutions/UniGetUI" }
  ],
  "Multimedia & Gaming": [
    { "Name": "VLC", "Id": "VideoLAN.VLC", "Desc": "Universal Video Player", "Url": "https://videolan.org" },
    { "Name": "PotPlayer", "Id": "Daum.PotPlayer", "Desc": "Advanced Video Player", "Url": "https://potplayer.daum.net" },
    { "Name": "MPC-HC", "Id": "clsid2.mpc-hc", "Desc": "Lightweight Video Player", "Url": "https://github.com/clsid2/mpc-hc" },
    { "Name": "OBS Studio", "Id": "OBSProject.OBSStudio", "Desc": "Streaming Software", "Url": "https://obsproject.com" },
    { "Name": "Audacity", "Id": "Audacity.Audacity", "Desc": "Audio Editor", "Url": "https://audacityteam.org" },
    { "Name": "Spotify", "Id": "Spotify.Spotify", "Desc": "Music Streaming", "Url": "https://spotify.com" },
    { "Name": "iTunes", "Id": "Apple.iTunes", "Desc": "Apple Media Player", "Url": "https://apple.com/itunes" },
    { "Name": "Steam", "Id": "Valve.Steam", "Desc": "Gaming Platform", "Url": "https://store.steampowered.com" },
    { "Name": "Epic Games", "Id": "EpicGames.EpicGamesLauncher", "Desc": "Game Store", "Url": "https://epicgames.com" },
    { "Name": "GOG Galaxy", "Id": "GOG.Galaxy", "Desc": "DRM-free Games", "Url": "https://gog.com/galaxy" },
    { "Name": "Ubisoft Connect", "Id": "Ubisoft.Connect", "Desc": "Ubisoft Games", "Url": "https://ubisoftconnect.com" },
    { "Name": "EA App", "Id": "ElectronicArts.EADesktop", "Desc": "EA Games Client", "Url": "https://ea.com" },
    { "Name": "ImageGlass", "Id": "DuongDieuPhap.ImageGlass", "Desc": "Fast & Modern Photo Viewer", "Url": "https://imageglass.org" },
    { "Name": "Shotcut", "Id": "Meltytech.Shotcut", "Desc": "Free open source video editor", "Url": "https://shotcut.org" },
    { "Name": "SteelSeries GG", "Id": "SteelSeries.GG", "Desc": "Audio and Peripheral Driver", "Url": "https://steelseries.gg" },
    { "Name": "Logitech G Hub", "Id": "Logitech.GHUB", "Desc": "Logitech Gear Driver", "Url": "https://logitechg.com" },
    { "Name": "Razer Synapse 4", "Id": "RazerInc.RazerInstaller.Synapse4", "Desc": "Razer Gear Driver", "Url": "https://razer.com" },
    { "Name": "EarTrumpet", "Id": "File-New-Project.EarTrumpet", "Desc": "Advanced Volume Control", "Url": "https://eartrumpet.app" }
  ],
  "Runtimes (Essential)": [
    { "Name": ".NET 8 Desktop", "Id": "Microsoft.DotNet.DesktopRuntime.8", "Desc": "LTS Desktop Runtime", "Url": "https://dotnet.microsoft.com" },
    { "Name": ".NET 10 Desktop", "Id": "Microsoft.DotNet.DesktopRuntime.10", "Desc": "Latest LTS Desktop Runtime", "Url": "https://dotnet.microsoft.com" },
    { "Name": "VC++ Redist 2015-2022", "Id": "Microsoft.VCRedist.2015+.x64", "Desc": "Critical for games/apps", "Url": "https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist" },
    { "Name": "Java 21 JRE (Temurin)", "Id": "EclipseAdoptium.Temurin.21.JRE", "Desc": "Open-source LTS Java Runtime", "Url": "https://adoptium.net" },
    { "Name": "DirectX Web Runtime", "Id": "Microsoft.DirectX", "Desc": "Older Game Support", "Url": "https://microsoft.com/download/details.aspx?id=35" }
  ]
}
'@

$script:InstallList  = [System.Collections.ArrayList]::new()
$script:TweakList    = [System.Collections.ArrayList]::new()
$script:FeatureList  = [System.Collections.ArrayList]::new()
$script:DebloatList  = [System.Collections.ArrayList]::new()
$script:WingetList   = [System.Collections.ArrayList]::new()
$script:ActiveTasks  = [System.Collections.ArrayList]::new()
$script:LogLineCount = 0
$script:LogErrorCount = 0
$script:MaxLogChars  = 200000

function Update-LogBadge {
    if (-not $lblLogCount) { return }
    if ($script:LogErrorCount -gt 0) {
        $lblLogCount.Text = "$($script:LogLineCount) LINES | $($script:LogErrorCount) ERR"
        $lblLogCount.Foreground = Get-VdBrush "#F85149"
    } elseif ($script:LogLineCount -gt 0) {
        $lblLogCount.Text = "$($script:LogLineCount) LINES"
        $lblLogCount.Foreground = Get-VdBrush "#58A6FF"
    } else {
        $lblLogCount.Text = "READY"
        $lblLogCount.Foreground = Get-VdBrush "#58A6FF"
    }
}

function Expand-AppLogDrawer {
    if ($logPanelGrid -and $logBox -and -not $script:logExpanded) {
        $logPanelGrid.Height = 160
        $logBox.Visibility = "Visible"
        if ($btnToggleLog) { $btnToggleLog.Content = "▼ Collapse" }
        $script:logExpanded = $true
    }
}

function Write-AppLog {
    param([string]$Text, [string]$Type = "INFO")
    if (-not $logBox) { return }
    $timestamp = Get-Date -Format 'HH:mm:ss'
    $logBox.AppendText("[$timestamp] [$Type] $Text`r`n")
    if ($logBox.Text.Length -gt $script:MaxLogChars) {
        $logBox.Text = $logBox.Text.Substring($logBox.Text.Length - [int]($script:MaxLogChars * 0.75))
    }
    $logBox.ScrollToEnd()
    $script:LogLineCount++
    if ($Type -eq "ERROR") { $script:LogErrorCount++ }
    Update-LogBadge
}

function Switch-AppTab {
    param([string]$TabName)
    $vCur = Get-UIElement "viewCurated"; $vWin = Get-UIElement "viewWinget"
    $bCur = Get-UIElement "btnTabCurated"; $bWin = Get-UIElement "btnTabWinget"
    if ($TabName -eq "winget") {
        if ($vCur) { $vCur.Visibility = "Collapsed" }
        if ($vWin) { $vWin.Visibility = "Visible" }
        if ($bCur) { $bCur.Tag = $null }
        if ($bWin) { $bWin.Tag = "Active" }
    } else {
        if ($vCur) { $vCur.Visibility = "Visible" }
        if ($vWin) { $vWin.Visibility = "Collapsed" }
        if ($bCur) { $bCur.Tag = "Active" }
        if ($bWin) { $bWin.Tag = $null }
    }
}

function Show-Page {
    param([string]$PageName)
    $pInst = Get-UIElement "pageInstall"; if ($pInst) { $pInst.Visibility = "Collapsed" }
    $pTwk  = Get-UIElement "pageTweaks";  if ($pTwk)  { $pTwk.Visibility  = "Collapsed" }
    $pCfg  = Get-UIElement "pageConfig";  if ($pCfg)  { $pCfg.Visibility  = "Collapsed" }
    $pDeb  = Get-UIElement "pageDebloat"; if ($pDeb)  { $pDeb.Visibility  = "Collapsed" }
    $pUpd  = Get-UIElement "pageUpdates"; if ($pUpd)  { $pUpd.Visibility  = "Collapsed" }
    $pBak  = Get-UIElement "pageBackup";  if ($pBak)  { $pBak.Visibility  = "Collapsed" }

    $bInst = Get-UIElement "btnMenuInstall"; if ($bInst) { $bInst.Tag = $null }
    $bTwk  = Get-UIElement "btnMenuTweaks";  if ($bTwk)  { $bTwk.Tag  = $null }
    $bCfg  = Get-UIElement "btnMenuConfig";  if ($bCfg)  { $bCfg.Tag  = $null }
    $bDeb  = Get-UIElement "btnMenuDebloat"; if ($bDeb)  { $bDeb.Tag  = $null }
    $bUpd  = Get-UIElement "btnMenuUpdates"; if ($bUpd)  { $bUpd.Tag  = $null }
    $bBak  = Get-UIElement "btnMenuBackup";  if ($bBak)  { $bBak.Tag  = $null }

    switch ($PageName) {
        "install" {
            if ($pInst) { $pInst.Visibility = "Visible" }
            if ($bInst) { $bInst.Tag = "Active" }
            Switch-AppTab "curated"
        }
        "winget"  {
            if ($pInst) { $pInst.Visibility = "Visible" }
            if ($bInst) { $bInst.Tag = "Active" }
            Switch-AppTab "winget"
        }
        "tweaks"  { if ($pTwk)  { $pTwk.Visibility  = "Visible" }; if ($bTwk)  { $bTwk.Tag  = "Active" } }
        "config"  { if ($pCfg)  { $pCfg.Visibility  = "Visible" }; if ($bCfg)  { $bCfg.Tag  = "Active" } }
        "debloat" { if ($pDeb)  { $pDeb.Visibility  = "Visible" }; if ($bDeb)  { $bDeb.Tag  = "Active" } }
        "updates" { if ($pUpd)  { $pUpd.Visibility  = "Visible" }; if ($bUpd)  { $bUpd.Tag  = "Active" } }
        "backup"  { if ($pBak)  { $pBak.Visibility  = "Visible" }; if ($bBak)  { $bBak.Tag  = "Active" } }
    }
}

function Test-WingetAvailable {
    $cmd = Get-Command winget -ErrorAction SilentlyContinue
    if ($cmd) { return $true }
    $appInst = Get-ChildItem -Path "$env:ProgramFiles\WindowsApps\Microsoft.DesktopAppInstaller_*_x64__8wekyb3d8bbwe\winget.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($appInst) { return $true }
    [System.Windows.MessageBox]::Show(
        "Winget (Windows Package Manager) is not installed or not accessible in this account.`nInstall 'App Installer' from the Microsoft Store or github.com/microsoft/winget-cli/releases.",
        "Winget Not Found", "OK", "Warning")
    return $false
}

# Hidden native-process runner shared by the UI thread and every background runspace.
$script:VdNativeLib = @'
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
'@
. ([scriptblock]::Create($script:VdNativeLib))

# Tweak state library loaded early so any background task can snapshot/restore immediately.
$script:TweakStateLib = @'
$VdStateRoot = 'HKCU:\Software\VDOWNS\TweakState'
$VdUltimatePlanGuid = 'c4e0702f-b217-4220-b268-5cbd645bac82'

function Get-VdRegSnapshot([string]$Path, [string]$Name) {
    $keyExisted = [bool](Test-Path -LiteralPath $Path)
    $snap = @{ Path = $Path; Name = $Name; Exists = $false; KeyExisted = $keyExisted }
    if ($keyExisted) {
        $key = Get-Item -LiteralPath $Path
        if ($key.GetValueNames() -contains $Name) {
            $snap.Exists = $true
            $snap.Kind = $key.GetValueKind($Name).ToString()
            $val = $key.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
            if ($val -is [byte[]] -or $snap.Kind -eq 'Binary') { $snap.Value = [Convert]::ToBase64String([byte[]]$val); $snap.IsBase64 = $true }
            elseif ($snap.Kind -eq 'MultiString') { $snap.Value = @($val | ForEach-Object { [string]$_ }) }
            else { $snap.Value = $val }
        }
    }
    $snap
}

function Restore-VdRegSnapshot($Snap) {
    if (-not $Snap) { return }
    if ($Snap.Exists) {
        if (-not (Test-Path -LiteralPath $Snap.Path)) { New-Item -Path $Snap.Path -Force | Out-Null }
        $v = $Snap.Value
        if ($Snap.IsBase64) { $v = [Convert]::FromBase64String($v) }
        elseif ($Snap.Kind -eq 'MultiString') {
            if ($v -is [pscustomobject] -and $v.PSObject.Properties['value']) { $v = $v.value }
            $v = [string[]]@($v)
        }
        New-ItemProperty -LiteralPath $Snap.Path -Name $Snap.Name -Value $v -PropertyType $Snap.Kind -Force -ErrorAction Stop | Out-Null
    } elseif (Test-Path -LiteralPath $Snap.Path) {
        $key = Get-Item -LiteralPath $Snap.Path -ErrorAction SilentlyContinue
        if ($key -and ($key.GetValueNames() -contains $Snap.Name)) {
            Remove-ItemProperty -LiteralPath $Snap.Path -Name $Snap.Name -Force -ErrorAction Stop
        }
        $keyWasAbsent = ($Snap.PSObject.Properties['KeyExisted'] -and -not $Snap.KeyExisted) -or ($Snap -is [hashtable] -and $Snap.ContainsKey('KeyExisted') -and -not $Snap.KeyExisted)
        if ($keyWasAbsent) {
            $after = Get-Item -LiteralPath $Snap.Path -ErrorAction SilentlyContinue
            $hasVals = $after -and ($after.GetValueNames().Count -gt 0)
            $hasSubs = $after -and ($after.PSObject.Properties['SubKeyCount'] -and $after.SubKeyCount -gt 0)
            if ($after -and -not $hasVals -and -not $hasSubs) {
                Remove-Item -LiteralPath $Snap.Path -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Save-VdTweakState([string]$TweakName, $Spec) {
    if (-not $Spec) { return }
    if (-not (Test-Path $VdStateRoot)) { New-Item -Path $VdStateRoot -Force | Out-Null }
    # Keep the very first snapshot: re-applying must not overwrite the true original
    if ((Get-Item -Path $VdStateRoot).GetValueNames() -contains $TweakName) { return }
    $items = foreach ($e in $Spec) {
        if ($e.Reg) {
            @{ Type = 'Reg'; Snap = (Get-VdRegSnapshot $e.Reg $e.Name) }
        } elseif ($e.Svc) {
            $svcKey = "HKLM:\SYSTEM\CurrentControlSet\Services\$($e.Svc)"
            $svc = Get-Service -Name $e.Svc -ErrorAction SilentlyContinue
            @{ Type = 'Svc'; Name = $e.Svc; WasRunning = [bool]($svc -and $svc.Status -eq 'Running')
               Start = (Get-VdRegSnapshot $svcKey 'Start'); Delayed = (Get-VdRegSnapshot $svcKey 'DelayedAutostart') }
        } elseif ($e.Key) {
            $subPath = "$($e.Key.TrimEnd('\'))\InprocServer32"
            @{ Type = 'Key'; Path = $e.Key; Existed = [bool](Test-Path -LiteralPath $e.Key); SubExisted = [bool](Test-Path -LiteralPath $subPath) }
        } elseif ($e.Hibernate) {
            $pKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Power'
            $h = (Get-ItemProperty -Path $pKey -Name HibernateEnabled -ErrorAction SilentlyContinue).HibernateEnabled
            if ($null -eq $h) {
                $h = (Get-ItemProperty -Path $pKey -Name HibernateEnabledDefault -ErrorAction SilentlyContinue).HibernateEnabledDefault
            }
            $hType = (Get-ItemProperty -Path $pKey -Name HiberFileType -ErrorAction SilentlyContinue).HiberFileType
            @{ Type = 'Hibernate'; Enabled = ($h -eq 1); HiberFileType = $hType }
        } elseif ($e.PowerPlan) {
            $m = [regex]::Match((powercfg /getactivescheme | Out-String), '[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}')
            if (-not $m.Success) { throw "Could not determine the active power plan GUID." }
            @{ Type = 'PowerPlan'; ActiveGuid = $m.Value }
        }
    }
    $json = ConvertTo-Json -InputObject @($items) -Depth 6 -Compress
    New-ItemProperty -Path $VdStateRoot -Name $TweakName -Value $json -PropertyType String -Force -ErrorAction Stop | Out-Null
}

function Restore-VdTweakState([string]$TweakName) {
    if (-not (Test-Path $VdStateRoot)) { return $false }
    $json = (Get-Item -Path $VdStateRoot).GetValue($TweakName)
    if (-not $json) { return $false }
    try {
        $parsed = $json | ConvertFrom-Json
    } catch {
        # Corrupted snapshot would otherwise lock Revert permanently; clear it and allow fallback Undo
        Remove-ItemProperty -Path $VdStateRoot -Name $TweakName -Force -ErrorAction SilentlyContinue
        return $false
    }
    foreach ($it in $parsed) {
        switch ($it.Type) {
            'Reg' { Restore-VdRegSnapshot $it.Snap }
            'Svc' {
                # Update Windows SCM directly via Set-Service so Start-Service does not fail with Error 1058
                $startVal = if ($it.Start -and $it.Start.Exists) { [int]$it.Start.Value } else { $null }
                $startupMap = @{ 2 = 'Automatic'; 3 = 'Manual'; 4 = 'Disabled' }
                if ($null -ne $startVal -and $startupMap.ContainsKey($startVal)) {
                    Set-Service -Name $it.Name -StartupType $startupMap[$startVal] -ErrorAction Stop
                } else {
                    Restore-VdRegSnapshot $it.Start
                }
                Restore-VdRegSnapshot $it.Delayed
                if ($it.WasRunning) { Start-Service -Name $it.Name -ErrorAction Stop }
            }
            'Key' {
                if (-not $it.Existed -and (Test-Path -LiteralPath $it.Path)) {
                    Remove-Item -LiteralPath $it.Path -Recurse -Force -ErrorAction Stop
                } elseif ($it.Existed -and $it.PSObject.Properties['SubExisted'] -and -not $it.SubExisted) {
                    $subPath = "$($it.Path.TrimEnd('\'))\InprocServer32"
                    if (Test-Path -LiteralPath $subPath) { Remove-Item -LiteralPath $subPath -Recurse -Force -ErrorAction Stop }
                }
            }
            'Hibernate' {
                if ($it.Enabled) {
                    powercfg /hibernate on | Out-Null
                    if ($it.PSObject.Properties['HiberFileType'] -and $it.HiberFileType -eq 0) {
                        powercfg /h /type reduced | Out-Null
                    }
                } else {
                    powercfg /hibernate off | Out-Null
                }
            }
            'PowerPlan' {
                if ($it.ActiveGuid) { powercfg /setactive $it.ActiveGuid | Out-Null }
                if ($it.ActiveGuid -ne $VdUltimatePlanGuid -and ((powercfg /list | Out-String) -match $VdUltimatePlanGuid)) {
                    powercfg /delete $VdUltimatePlanGuid 2>$null | Out-Null
                    $global:LASTEXITCODE = 0
                }
            }
        }
    }
    Remove-ItemProperty -Path $VdStateRoot -Name $TweakName -Force -ErrorAction SilentlyContinue
    return $true
}
'@

# Background task library (src/lib/Tasks.ps1), loaded into every task runspace.
$script:VdTasksLib = @'
# Background task library. Loaded (together with VdNative.ps1 and TweakState.ps1) into every
# runspace started by Start-VdTask, and dot-sourced directly by the Pester tests.
#
# $SH is a synchronized hashtable from New-VdTaskContext: Window (for its Dispatcher), LogBox and
# optionally ProgressBar/ProgressText. Every UI update is marshalled to the UI thread here, so the
# task functions themselves never touch WPF objects. All UI helpers are no-ops without a window.

function Test-VdDispatcherOpen($SH) {
    if (-not ($SH -and $SH.Window -and $SH.Window.Dispatcher)) { return $false }
    $disp = $SH.Window.Dispatcher
    if ($disp.PSObject.Properties['HasShutdownStarted'] -and $disp.HasShutdownStarted) { return $false }
    if ($disp.PSObject.Properties['HasShutdownFinished'] -and $disp.HasShutdownFinished) { return $false }
    return $true
}

# Each helper calls Dispatcher.Invoke itself, with the [action] literal next to the values it
# uses (the same pattern as the original handlers). UI errors never abort a background task.
function Write-VdTaskLog {
    param($SH, [string]$Text, [string]$Type = 'INFO')
    if (-not (Test-VdDispatcherOpen $SH) -or -not $SH.LogBox) { return }
    $line = "[$(Get-Date -Format 'HH:mm:ss')] [$Type] $Text`r`n"
    try { $SH.Window.Dispatcher.Invoke([action]{ $SH.LogBox.AppendText($line); $SH.LogBox.ScrollToEnd() }) }
    catch { Write-Verbose "Log line dropped: $($_.Exception.Message)" }
}

function Write-VdTaskRaw {
    param($SH, [string]$Text)
    if (-not (Test-VdDispatcherOpen $SH) -or -not $SH.LogBox) { return }
    $line = "$Text`r`n"
    try { $SH.Window.Dispatcher.Invoke([action]{ $SH.LogBox.AppendText($line); $SH.LogBox.ScrollToEnd() }) }
    catch { Write-Verbose "Output line dropped: $($_.Exception.Message)" }
}

function Set-VdTaskProgress {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Text', Justification = 'Used inside the Dispatcher [action] block')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Percent', Justification = 'Used inside the Dispatcher [action] block')]
    param($SH, [string]$Text, [int]$Percent)
    if (-not (Test-VdDispatcherOpen $SH)) { return }
    try {
        $SH.Window.Dispatcher.Invoke([action]{
            if ($SH.ProgressText) { $SH.ProgressText.Text = $Text }
            if ($SH.ProgressBar) { $SH.ProgressBar.Value = $Percent }
        })
    } catch { Write-Verbose "Progress update dropped: $($_.Exception.Message)" }
}

function Show-VdTaskMessage {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Text', Justification = 'Used inside the Dispatcher [action] block')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Title', Justification = 'Used inside the Dispatcher [action] block')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Buttons', Justification = 'Used inside the Dispatcher [action] block')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Icon', Justification = 'Used inside the Dispatcher [action] block')]
    param($SH, [string]$Text, [string]$Title, [string]$Buttons = 'OK', [string]$Icon = 'Information')
    if (-not (Test-VdDispatcherOpen $SH)) { return }
    try { $SH.Window.Dispatcher.Invoke([action]{ [void][System.Windows.MessageBox]::Show($Text, $Title, $Buttons, $Icon) }) }
    catch { Write-Verbose "Message box skipped: $($_.Exception.Message)" }
}

# ---- winget -------------------------------------------------------------------------------

$script:VdWingetUpdateNotApplicable = -1978335189   # 0x8A15002B APPINSTALLER_CLI_ERROR_UPDATE_NOT_APPLICABLE
$script:VdWingetAlreadyInstalled    = -1978335135   # 0x8A150061 APPINSTALLER_CLI_ERROR_PACKAGE_ALREADY_INSTALLED
$script:VdWingetNoAppsFound         = -1978335212   # 0x8A150014 APPINSTALLER_CLI_ERROR_NO_APPLICATIONS_FOUND
$script:VdWingetRebootRequired      = -1978334967   # 0x8A150109 APPINSTALLER_CLI_ERROR_INSTALL_REBOOT_REQUIRED_TO_FINISH

function Get-VdWingetExitStatus([int]$Code, [string]$Action) {
    if ($Code -eq 0) { return 'Success' }
    if ($Code -in @(3010, 1641, $script:VdWingetRebootRequired)) { return 'RebootRequired' }
    if ($Action -eq 'install' -and $Code -in @($script:VdWingetAlreadyInstalled, $script:VdWingetUpdateNotApplicable)) { return 'AlreadyInstalled' }
    if ($Action -eq 'uninstall' -and $Code -eq $script:VdWingetNoAppsFound) { return 'NotInstalled' }
    return 'Failed'
}

function Get-VdErrorSnippet([string]$Output, [string]$ErrText) {
    $combined = @()
    if (-not [string]::IsNullOrWhiteSpace($ErrText)) { $combined += ($ErrText -split "`r?`n") }
    if (-not [string]::IsNullOrWhiteSpace($Output)) { $combined += ($Output -split "`r?`n") }
    $clean = @($combined | ForEach-Object { ($_ -split "`r")[-1].Trim() } | Where-Object {
        $_ -ne '' -and $_ -notmatch '^[-\\|/]+$' -and $_ -notmatch '[\u2580-\u259F]'
    })
    if ($clean.Count -eq 0) { return '' }
    return (($clean | Select-Object -Last 2) -join ' | ')
}

function Invoke-VdWingetBatch {
    param([object[]]$Apps, [ValidateSet('install', 'uninstall')][string]$Action, $SH)
    $verb = if ($Action -eq 'install') { 'Installing' } else { 'Uninstalling' }
    $done = 0; $failed = 0; $skipped = 0; $rebootNeeded = $false; $i = 0; $total = @($Apps).Count
    if ($total -eq 0) { return }
    foreach ($app in $Apps) {
        $i++
        Set-VdTaskProgress -SH $SH -Text "${verb}: $($app.Name) ($i / $total)" -Percent ([math]::Round((($i - 1) / $total) * 100))
        $wgArgs = if ($Action -eq 'install') {
            @('install', '--id', $app.Id, '-e', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
        } else {
            @('uninstall', '--id', $app.Id, '-e', '--silent', '--accept-source-agreements', '--disable-interactivity', '--force')
        }
        if ($Action -eq 'install' -and $app.Source) { $wgArgs += @('--source', "$($app.Source)") }
        try {
            $res = Invoke-VdNative 'winget.exe' $wgArgs 'UTF8'
            $code = $res.ExitCode
            $status = Get-VdWingetExitStatus -Code $code -Action $Action
            switch ($status) {
                'Success' {
                    $done++
                    Write-VdTaskLog -SH $SH -Text "$(if ($Action -eq 'install') { 'Installed' } else { 'Uninstalled' }): $($app.Name)" -Type 'SUCCESS'
                }
                'RebootRequired' {
                    $done++; $rebootNeeded = $true
                    Write-VdTaskLog -SH $SH -Text "$(if ($Action -eq 'install') { 'Installed' } else { 'Uninstalled' }) (reboot required): $($app.Name)" -Type 'WARN'
                }
                'AlreadyInstalled' {
                    $skipped++
                    Write-VdTaskLog -SH $SH -Text "Already installed: $($app.Name)" -Type 'INFO'
                }
                'NotInstalled' {
                    $skipped++
                    Write-VdTaskLog -SH $SH -Text "Not installed (skipped): $($app.Name)" -Type 'INFO'
                }
                default {
                    $failed++
                    $detail = Get-VdErrorSnippet -Output $res.Output -ErrText $res.Error
                    $suffix = if ($detail) { " - $detail" } else { '' }
                    Write-VdTaskLog -SH $SH -Text "Failed to $Action $($app.Name) (winget exit code $code)$suffix" -Type 'ERROR'
                }
            }
        } catch {
            $failed++
            Write-VdTaskLog -SH $SH -Text "$($app.Name) - $($_.Exception.Message)" -Type 'ERROR'
        }
        Set-VdTaskProgress -SH $SH -Text "${verb}: $($app.Name) ($i / $total)" -Percent ([math]::Round(($i / $total) * 100))
    }
    $summary = "$verb finished: $done succeeded, $failed failed, $skipped skipped."
    if ($rebootNeeded) { $summary += ' Restart required.' }
    Set-VdTaskProgress -SH $SH -Text $summary -Percent 100
    Write-VdTaskLog -SH $SH -Text $summary -Type $(if ($failed -gt 0) { 'WARN' } else { 'INFO' })
}

function Invoke-VdWingetQuery {
    param([ValidateSet('list', 'search')][string]$Kind, [string]$Query, $SH)
    $wgArgs = if ($Kind -eq 'list') {
        @('list', '--accept-source-agreements', '--disable-interactivity')
    } else {
        $cleanQuery = if ($null -eq $Query) { '' } else { ($Query -replace '[\x00-\x1F\x7F]', '').Trim() }
        @('search', '--query', $cleanQuery, '--accept-source-agreements', '--disable-interactivity')
    }
    $r = Invoke-VdNative 'winget.exe' $wgArgs 'UTF8'
    if ($r.ExitCode -ne 0 -and $r.ExitCode -ne $script:VdWingetNoAppsFound) {
        $detail = Get-VdErrorSnippet -Output $r.Output -ErrText $r.Error
        Write-VdTaskLog -SH $SH -Text "Winget $Kind returned exit code $($r.ExitCode)$(if ($detail) { ": $detail" })" -Type 'ERROR'
    }
    @(ConvertFrom-VdWingetTable $r.Output)
}

# ---- tweaks -------------------------------------------------------------------------------

# Apply: snapshot first (skip the tweak if that fails, so Revert can always restore), create
# missing registry keys, run the Do block with ErrorAction Stop and check native exit codes.
# Revert: restore the exact snapshot, or fall back to the generic Undo block.
function Invoke-VdTweakBatch {
    param([object[]]$Tweaks, [ValidateSet('Apply', 'Revert')][string]$Mode, $SH)
    $ErrorActionPreference = 'Stop'
    $count = 0
    $restartExplorer = $false
    foreach ($item in $Tweaks) {
        $tName = $item.Name
        $hadSnap = $false
        $savedNewSnap = $false
        try {
            $global:LASTEXITCODE = 0
            if ($Mode -eq 'Apply') {
                if ($item.State -and (Test-Path $VdStateRoot)) {
                    $hadSnap = ((Get-Item -Path $VdStateRoot).GetValueNames() -contains $tName)
                }
                Save-VdTweakState $tName $item.State
                $savedNewSnap = (-not $hadSnap) -and [bool]$item.State
                foreach ($e in @($item.State)) { if ($e -and $e.Reg -and -not (Test-Path -LiteralPath $e.Reg)) { New-Item -Path $e.Reg -Force | Out-Null } }
                $null = & ([scriptblock]::Create($item.ScriptStr))
                $how = ''
            } else {
                $restored = Restore-VdTweakState $tName
                if ($restored) {
                    $how = ' - original state restored'
                } else {
                    foreach ($e in @($item.State)) { if ($e -and $e.Reg -and -not (Test-Path -LiteralPath $e.Reg)) { New-Item -Path $e.Reg -Force | Out-Null } }
                    $null = & ([scriptblock]::Create($item.ScriptStr))
                    $how = ' - default undo applied (no snapshot)'
                }
            }
            if ($LASTEXITCODE -ne 0) { throw "command exited with code $LASTEXITCODE" }
            $count++
            $needsExp = if ($item.ContainsKey('NeedsExplorerRestart')) { [bool]$item.NeedsExplorerRestart } else { $true }
            if ($needsExp) { $restartExplorer = $true }
            Write-VdTaskLog -SH $SH -Text "$(if ($Mode -eq 'Apply') { 'Applied' } else { 'Reverted' }): $tName$how" -Type 'SUCCESS'
        } catch {
            if ($Mode -eq 'Apply' -and $savedNewSnap -and (Test-Path $VdStateRoot)) {
                Remove-ItemProperty -Path $VdStateRoot -Name $tName -Force -ErrorAction SilentlyContinue
            }
            Write-VdTaskLog -SH $SH -Text "Failed to $($Mode.ToLower()): $tName - $($_.Exception.Message)" -Type 'ERROR'
        }
    }
    if ($count -gt 0 -and $restartExplorer) {
        Write-VdTaskLog -SH $SH -Text 'Refreshing Windows Explorer...' -Type 'INFO'
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 600
        if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) {
            try { Start-Process 'explorer.exe' -ErrorAction SilentlyContinue } catch { Write-Verbose "Explorer restart skipped." }
        }
    }
    return $count
}

# ---- debloat ------------------------------------------------------------------------------

function Invoke-VdDebloat {
    param([object[]]$Items, [bool]$Provisioned, $SH)
    $removed = 0
    if ($PSVersionTable.PSEdition -eq 'Core') {
        try { Import-Module Appx -UseWindowsPowerShell -WarningAction SilentlyContinue -ErrorAction SilentlyContinue } catch { Write-Verbose "Appx compat import skipped." }
    }
    try {
        $allPkgs = @(Get-AppxPackage -ErrorAction Stop | Where-Object { -not $_.NonRemovable -and -not $_.IsFramework })
    } catch {
        Write-VdTaskLog -SH $SH -Text "Could not enumerate installed Store apps: $($_.Exception.Message)" -Type 'ERROR'
        return 0
    }
    $allProv = if ($Provisioned) { @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue) } else { @() }
    $seenPkgs = @{}
    $seenProv = @{}
    foreach ($item in $Items) {
        foreach ($p in $item.Patterns) {
            foreach ($pkg in @($allPkgs | Where-Object { $_.Name -like $p })) {
                if ($seenPkgs.ContainsKey($pkg.PackageFullName)) { continue }
                $seenPkgs[$pkg.PackageFullName] = $true
                try {
                    Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction Stop
                    $removed++
                    Write-VdTaskLog -SH $SH -Text "Removed: $($pkg.Name)" -Type 'SUCCESS'
                } catch {
                    Write-VdTaskLog -SH $SH -Text "Could not remove $($pkg.Name): $($_.Exception.Message)" -Type 'WARN'
                }
            }
            foreach ($prov in @($allProv | Where-Object { $_.DisplayName -like $p })) {
                if ($seenProv.ContainsKey($prov.PackageName)) { continue }
                $seenProv[$prov.PackageName] = $true
                try {
                    Remove-AppxProvisionedPackage -Online -PackageName $prov.PackageName -ErrorAction Stop | Out-Null
                    $removed++
                    Write-VdTaskLog -SH $SH -Text "Removed provisioned package (new users): $($prov.DisplayName)" -Type 'SUCCESS'
                } catch {
                    Write-VdTaskLog -SH $SH -Text "Could not remove provisioned $($prov.DisplayName): $($_.Exception.Message)" -Type 'WARN'
                }
            }
        }
    }
    return $removed
}

# ---- live console -------------------------------------------------------------------------

# Streams a process' stdout into the log line by line; stderr is drained asynchronously.
function Invoke-VdStream {
    param(
        [string]$FileName,
        [string]$Arguments = '',
        [string[]]$ArgList = @(),
        $SH
    )
    $exitCode = $null
    $proc = $null
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $FileName
        $psi.Arguments = if ($ArgList -and $ArgList.Count -gt 0) { Format-VdNativeArgList $ArgList } else { $Arguments }
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        # winget writes UTF-8; sfc writes UTF-16LE; classic tools use the OEM code page
        $encMode = if ($FileName -match '(^|[\\/])winget(\.exe)?$') { 'UTF8' } elseif ($FileName -match '(^|[\\/])sfc(\.exe)?$') { 'UTF16' } else { '' }
        $enc = Get-VdProcessEncoding $encMode
        $psi.StandardOutputEncoding = $enc
        $psi.StandardErrorEncoding = $enc
        $proc = [System.Diagnostics.Process]::Start($psi)
        try { $proc.StandardInput.Close() } catch { Write-Verbose "Stream stdin close skipped." }
        $errTask = $proc.StandardError.ReadToEndAsync()
        while ($null -ne ($line = $proc.StandardOutput.ReadLine())) {
            $line = ($line -replace "`0", '').TrimEnd()
            # drop empty lines and winget/dism progress animation
            if ($line.Trim() -eq '' -or $line.Trim() -match '^[-\\|/]$' -or $line -match '[\u2580-\u259F]') { continue }
            Write-VdTaskRaw -SH $SH -Text $line
        }
        $proc.WaitForExit()
        $errOut = ($errTask.Result -replace "`0", '').Trim()
        if ($errOut) { Write-VdTaskRaw -SH $SH -Text $errOut }
        $exitCode = $proc.ExitCode
    } catch {
        Write-VdTaskRaw -SH $SH -Text "ERROR: $($_.Exception.Message)"
    } finally {
        if ($proc) {
            if (-not $proc.HasExited) { try { $proc.Kill() } catch { Write-Verbose "Stream cleanup kill skipped." } }
            $proc.Dispose()
        }
    }
    $isWinget = ($FileName -match '(^|[\\/])winget(\.exe)?$')
    $status = if ($null -eq $exitCode) {
        'FAILED TO START'
    } elseif ($exitCode -eq 0) {
        'COMPLETED (exit code 0)'
    } elseif ($exitCode -eq 3010) {
        'COMPLETED (restart required, exit code 3010)'
    } elseif ($isWinget -and $exitCode -in @($script:VdWingetUpdateNotApplicable, $script:VdWingetAlreadyInstalled)) {
        'COMPLETED (already up to date)'
    } else {
        "FINISHED WITH ERRORS (exit code $exitCode)"
    }
    Write-VdTaskRaw -SH $SH -Text "`r`n--- PROCESS $status ---"
    return $exitCode
}

# ---- safe temp cleanup --------------------------------------------------------------------

function Clear-VdTempDirectory {
    param([string]$TempPath)
    if ([string]::IsNullOrWhiteSpace($TempPath)) { throw "Refused temp cleanup: target path is empty." }
    if (-not [System.IO.Path]::IsPathRooted($TempPath)) { throw "Refused temp cleanup: path is not rooted ($TempPath)." }
    $full = [System.IO.Path]::GetFullPath($TempPath).TrimEnd('\', '/')
    if ($full.Length -le 3) { throw "Refused temp cleanup: path points to drive root ($full)." }
    if (-not (Test-Path -LiteralPath $full -PathType Container)) { return [pscustomobject]@{ Removed = 0; Skipped = 0 } }
    $rootItem = Get-Item -LiteralPath $full -Force -ErrorAction Stop
    if (($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "Refused temp cleanup: target directory is a reparse point ($full)."
    }

    $removed = 0; $skipped = 0
    foreach ($child in @(Get-ChildItem -LiteralPath $full -Force -ErrorAction SilentlyContinue)) {
        # Never follow NTFS junctions or symlinks when deleting as Administrator
        if (($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            $skipped++
            continue
        }
        # Never remove active VDOWNS scratch folders
        if ($child.Name -like 'VDOWNS_*') {
            $skipped++
            continue
        }
        try {
            if ($child.PSIsContainer) {
                $hasLink = @(Get-ChildItem -LiteralPath $child.FullName -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 }).Count -gt 0
                if ($hasLink) { $skipped++; continue }
            }
            Remove-Item -LiteralPath $child.FullName -Recurse -Force -ErrorAction Stop
            $removed++
        } catch {
            $skipped++
        }
    }
    return [pscustomobject]@{ Removed = $removed; Skipped = $skipped }
}

function New-VdWorkDir([string]$Prefix) {
    $base = if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        Join-Path $env:LOCALAPPDATA "VDOWNS\Temp"
    } elseif (-not [string]::IsNullOrWhiteSpace($env:TEMP)) {
        $env:TEMP
    } else {
        [System.IO.Path]::GetTempPath()
    }
    $dir = Join-Path $base ("VDOWNS_${Prefix}_" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null
    return $dir
}

# ---- backup / restore / Quick Boost -------------------------------------------------------

function Invoke-VdConfigBackup {
    param([string]$DestZip, $SH)
    $tempDir = $null
    $tmpZip = "$DestZip.tmp"
    try {
        $tempDir = New-VdWorkDir 'Backup'
        $backedUp = 0

        # 1. VS Code Settings & Extensions Manifest
        $vscodePath = Join-Path $env:APPDATA "Code\User"
        if (Test-Path -LiteralPath $vscodePath) {
            $vsTarget = Join-Path $tempDir "VSCode_User"
            New-Item -ItemType Directory -Path $vsTarget -Force | Out-Null
            $vsItems = @(Get-ChildItem -LiteralPath $vscodePath -Exclude "workspaceStorage", "globalStorage", "History" -ErrorAction SilentlyContinue)
            if ($vsItems.Count -gt 0) {
                $vsItems | Copy-Item -Destination $vsTarget -Recurse -Force -ErrorAction Stop
                $backedUp++
                Write-VdTaskLog -SH $SH -Text "Backed up VS Code user configurations." -Type "INFO"
            }
        }
        try {
            $codeCmd = Get-Command code -ErrorAction SilentlyContinue
            if ($codeCmd) {
                $r = Invoke-VdNative 'cmd.exe' @('/d', '/c', 'code', '--list-extensions') 'UTF8'
                if ($r.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($r.Output)) {
                    Set-Content -LiteralPath (Join-Path $tempDir "vscode_extensions.txt") -Value $r.Output -Encoding UTF8 -ErrorAction Stop
                    $backedUp++
                    Write-VdTaskLog -SH $SH -Text "Exported VS Code extensions manifest." -Type "INFO"
                }
            }
        } catch { Write-VdTaskLog -SH $SH -Text "Could not export the VS Code extension list: $($_.Exception.Message)" -Type "WARN" }

        # 2. Cursor Settings
        $cursorPath = Join-Path $env:APPDATA "Cursor\User"
        if (Test-Path -LiteralPath $cursorPath) {
            $curTarget = Join-Path $tempDir "Cursor_User"
            New-Item -ItemType Directory -Path $curTarget -Force | Out-Null
            $curItems = @(Get-ChildItem -LiteralPath $cursorPath -Exclude "workspaceStorage", "globalStorage", "History" -ErrorAction SilentlyContinue)
            if ($curItems.Count -gt 0) {
                $curItems | Copy-Item -Destination $curTarget -Recurse -Force -ErrorAction Stop
                $backedUp++
                Write-VdTaskLog -SH $SH -Text "Backed up Cursor user configurations." -Type "INFO"
            }
        }

        # 3. Git Config
        $gitConfig = Join-Path $env:USERPROFILE ".gitconfig"
        if (Test-Path -LiteralPath $gitConfig) {
            Copy-Item -LiteralPath $gitConfig -Destination (Join-Path $tempDir ".gitconfig") -Force -ErrorAction Stop
            $backedUp++
            Write-VdTaskLog -SH $SH -Text "Backed up Git configuration (.gitconfig)." -Type "INFO"
        }

        # 4. PowerShell Profiles ($PROFILE is not set inside a background runspace)
        $docsDir = [Environment]::GetFolderPath('MyDocuments')
        $winPsProfile = Join-Path $docsDir "WindowsPowerShell\Microsoft.PowerShell_profile.ps1"
        $pwshProfile  = Join-Path $docsDir "PowerShell\Microsoft.PowerShell_profile.ps1"
        if (Test-Path -LiteralPath $winPsProfile) {
            Copy-Item -LiteralPath $winPsProfile -Destination (Join-Path $tempDir "Microsoft.PowerShell_profile.ps1") -Force -ErrorAction Stop
            $backedUp++
            Write-VdTaskLog -SH $SH -Text "Backed up Windows PowerShell profile." -Type "INFO"
        }
        if (Test-Path -LiteralPath $pwshProfile) {
            Copy-Item -LiteralPath $pwshProfile -Destination (Join-Path $tempDir "PowerShell7_profile.ps1") -Force -ErrorAction Stop
            $backedUp++
            Write-VdTaskLog -SH $SH -Text "Backed up PowerShell 7 profile." -Type "INFO"
        }

        # 5. Windows Terminal
        $wtPath = Join-Path $env:LOCALAPPDATA "Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json"
        if (Test-Path -LiteralPath $wtPath) {
            Copy-Item -LiteralPath $wtPath -Destination (Join-Path $tempDir "Terminal_settings.json") -Force -ErrorAction Stop
            $backedUp++
            Write-VdTaskLog -SH $SH -Text "Backed up Windows Terminal settings." -Type "INFO"
        }

        # 6. Notepad++
        $nppPath = Join-Path $env:APPDATA "Notepad++"
        if (Test-Path -LiteralPath $nppPath) {
            Copy-Item -LiteralPath $nppPath -Destination (Join-Path $tempDir "NotepadPlusPlus") -Recurse -Force -ErrorAction Stop
            $backedUp++
            Write-VdTaskLog -SH $SH -Text "Backed up Notepad++ settings." -Type "INFO"
        }

        # 7. SSH Config (host mappings only, keys excluded for safety)
        $sshConfig = Join-Path $env:USERPROFILE ".ssh\config"
        if (Test-Path -LiteralPath $sshConfig) {
            $sshTarget = Join-Path $tempDir "SSH_Config"
            New-Item -ItemType Directory -Path $sshTarget -Force | Out-Null
            Copy-Item -LiteralPath $sshConfig -Destination (Join-Path $sshTarget "config") -Force -ErrorAction Stop
            $backedUp++
            Write-VdTaskLog -SH $SH -Text "Backed up SSH host mappings." -Type "INFO"
        }

        if ($backedUp -eq 0 -or @(Get-ChildItem -LiteralPath $tempDir).Count -eq 0) {
            Write-VdTaskLog -SH $SH -Text "No supported developer configurations found to back up. Existing archive untouched." -Type "WARN"
            Show-VdTaskMessage -SH $SH -Text "No supported developer configurations were found on this account." -Title "Nothing to Back Up" -Buttons "OK" -Icon "Warning"
            return
        }

        # Compress to temp file first, then atomically replace destination so failed compress never deletes an existing backup
        Write-VdTaskLog -SH $SH -Text "Compressing developer backup snapshot into ZIP..." -Type "ACTION"
        if (Test-Path -LiteralPath $tmpZip) { Remove-Item -LiteralPath $tmpZip -Force }
        Compress-Archive -Path "$tempDir\*" -DestinationPath $tmpZip -Force -ErrorAction Stop
        Move-Item -LiteralPath $tmpZip -Destination $DestZip -Force -ErrorAction Stop

        Write-VdTaskLog -SH $SH -Text "AppData Developer Backup completed successfully ($backedUp item groups): $DestZip" -Type "SUCCESS"
        Show-VdTaskMessage -SH $SH -Text "AppData configurations backup complete!`nFile: $DestZip" -Title "Backup Complete" -Buttons "OK" -Icon "Information"
    } catch {
        Write-VdTaskLog -SH $SH -Text "Backup failed: $($_.Exception.Message)" -Type "ERROR"
    } finally {
        if (Test-Path -LiteralPath $tmpZip) { Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue }
        if ($tempDir -and (Test-Path -LiteralPath $tempDir)) { Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Invoke-VdConfigRestore {
    param(
        [string]$SrcZip,
        $SH,
        [int]$MaxEntries = 2000,
        [long]$MaxTotalBytes = 536870912
    )
    $tempDir = $null
    $safetyDir = $null
    try {
        $tempDir = New-VdWorkDir 'Restore'
        # Extract manually so no entry can escape the temp folder (zip-slip) or exhaust disk space (zip-bomb)
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $sep = [System.IO.Path]::DirectorySeparatorChar
        $rootFull = [System.IO.Path]::GetFullPath($tempDir).TrimEnd('\', '/') + $sep
        $zip = [System.IO.Compression.ZipFile]::OpenRead($SrcZip)
        try {
            if ($zip.Entries.Count -gt $MaxEntries) {
                throw "Archive contains too many entries ($($zip.Entries.Count) > $MaxEntries); restore aborted."
            }
            [long]$totalUncompressed = 0
            foreach ($entry in $zip.Entries) {
                $totalUncompressed += $entry.Length
                if ($totalUncompressed -gt $MaxTotalBytes) {
                    throw "Archive exceeds maximum safe uncompressed size ($([math]::Round($MaxTotalBytes / 1MB)) MB); restore aborted."
                }
                $target = [System.IO.Path]::GetFullPath((Join-Path $tempDir $entry.FullName))
                if (-not $target.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
                    throw "Unsafe path in archive, restore aborted: $($entry.FullName)"
                }
                if ($entry.FullName.EndsWith('/') -or $entry.FullName.EndsWith('\')) {
                    New-Item -ItemType Directory -Path $target -Force | Out-Null
                    continue
                }
                New-Item -ItemType Directory -Path (Split-Path $target -Parent) -Force | Out-Null
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
            }
        } finally { $zip.Dispose() }

        # Save everything that is about to be overwritten; abort if that fails
        $docsDirSafe = [Environment]::GetFolderPath('MyDocuments')
        $localBase = if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) { $env:LOCALAPPDATA } else { [System.IO.Path]::GetTempPath() }
        $safetyDir = Join-Path $localBase ("VDOWNS\PreRestore_" + (Get-Date -Format 'yyyyMMdd_HHmmss'))
        $currentItems = @(
            @{ Zip = "VSCode_User";                      Path = (Join-Path $env:APPDATA "Code\User"); Dir = $true },
            @{ Zip = "Cursor_User";                      Path = (Join-Path $env:APPDATA "Cursor\User"); Dir = $true },
            @{ Zip = ".gitconfig";                       Path = (Join-Path $env:USERPROFILE ".gitconfig") },
            @{ Zip = "Microsoft.PowerShell_profile.ps1"; Path = (Join-Path $docsDirSafe "WindowsPowerShell\Microsoft.PowerShell_profile.ps1") },
            @{ Zip = "PowerShell7_profile.ps1";          Path = (Join-Path $docsDirSafe "PowerShell\Microsoft.PowerShell_profile.ps1") },
            @{ Zip = "Terminal_settings.json";           Path = (Join-Path $localBase "Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json") },
            @{ Zip = "NotepadPlusPlus";                  Path = (Join-Path $env:APPDATA "Notepad++"); Dir = $true },
            @{ Zip = "SSH_Config";                       Path = (Join-Path $env:USERPROFILE ".ssh\config") }
        )
        $saved = 0
        foreach ($ci in $currentItems) {
            if (-not (Test-Path -LiteralPath (Join-Path $tempDir $ci.Zip)) -or -not (Test-Path -LiteralPath $ci.Path)) { continue }
            $dest = Join-Path $safetyDir $ci.Zip
            if ($ci.Dir) {
                New-Item -ItemType Directory -Path $dest -Force -ErrorAction Stop | Out-Null
                $existing = @(Get-ChildItem -LiteralPath $ci.Path -Exclude "workspaceStorage", "globalStorage", "History" -ErrorAction SilentlyContinue)
                if ($existing.Count -gt 0) { $existing | Copy-Item -Destination $dest -Recurse -Force -ErrorAction Stop }
            } else {
                New-Item -ItemType Directory -Path (Split-Path $dest -Parent) -Force -ErrorAction Stop | Out-Null
                Copy-Item -LiteralPath $ci.Path -Destination $dest -Force -ErrorAction Stop
            }
            $saved++
        }
        if ($saved -gt 0) { Write-VdTaskLog -SH $SH -Text "Current settings saved before restore: $safetyDir" -Type "INFO" }

        # Restore VS Code
        $vsSrc = Join-Path $tempDir "VSCode_User"
        if ((Test-Path -LiteralPath $vsSrc) -and @(Get-ChildItem -LiteralPath $vsSrc).Count -gt 0) {
            $vscodeDest = Join-Path $env:APPDATA "Code\User"
            New-Item -ItemType Directory -Path $vscodeDest -Force -ErrorAction Stop | Out-Null
            Get-ChildItem -LiteralPath $vsSrc | Copy-Item -Destination $vscodeDest -Recurse -Force -ErrorAction Stop
            Write-VdTaskLog -SH $SH -Text "Restored VS Code configurations." -Type "SUCCESS"
        }

        # Restore Git Config
        $gitSrc = Join-Path $tempDir ".gitconfig"
        if (Test-Path -LiteralPath $gitSrc) {
            Copy-Item -LiteralPath $gitSrc -Destination (Join-Path $env:USERPROFILE ".gitconfig") -Force -ErrorAction Stop
            Write-VdTaskLog -SH $SH -Text "Restored Git configuration." -Type "SUCCESS"
        }

        # Restore Cursor
        $curSrc = Join-Path $tempDir "Cursor_User"
        if ((Test-Path -LiteralPath $curSrc) -and @(Get-ChildItem -LiteralPath $curSrc).Count -gt 0) {
            $cursorDest = Join-Path $env:APPDATA "Cursor\User"
            New-Item -ItemType Directory -Path $cursorDest -Force -ErrorAction Stop | Out-Null
            Get-ChildItem -LiteralPath $curSrc | Copy-Item -Destination $cursorDest -Recurse -Force -ErrorAction Stop
            Write-VdTaskLog -SH $SH -Text "Restored Cursor configurations." -Type "SUCCESS"
        }

        # Restore PowerShell Profiles ($PROFILE is not set inside a background runspace)
        $docsDir = [Environment]::GetFolderPath('MyDocuments')
        $profileMap = @(
            @{ Src = "Microsoft.PowerShell_profile.ps1"; Dest = Join-Path $docsDir "WindowsPowerShell\Microsoft.PowerShell_profile.ps1"; Label = "Windows PowerShell" },
            @{ Src = "PowerShell7_profile.ps1";          Dest = Join-Path $docsDir "PowerShell\Microsoft.PowerShell_profile.ps1";        Label = "PowerShell 7" }
        )
        foreach ($pm in $profileMap) {
            $srcFile = Join-Path $tempDir $pm.Src
            if (Test-Path -LiteralPath $srcFile) {
                New-Item -ItemType Directory -Path (Split-Path $pm.Dest -Parent) -Force -ErrorAction Stop | Out-Null
                Copy-Item -LiteralPath $srcFile -Destination $pm.Dest -Force -ErrorAction Stop
                Write-VdTaskLog -SH $SH -Text "Restored $($pm.Label) profile." -Type "SUCCESS"
            }
        }

        # Restore Windows Terminal
        $wtSrc = Join-Path $tempDir "Terminal_settings.json"
        if (Test-Path -LiteralPath $wtSrc) {
            $wtDest = Join-Path $localBase "Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState"
            if (Test-Path -LiteralPath $wtDest) {
                Copy-Item -LiteralPath $wtSrc -Destination (Join-Path $wtDest "settings.json") -Force -ErrorAction Stop
                Write-VdTaskLog -SH $SH -Text "Restored Windows Terminal settings." -Type "SUCCESS"
            }
        }

        # Restore Notepad++
        $nppSrc = Join-Path $tempDir "NotepadPlusPlus"
        if ((Test-Path -LiteralPath $nppSrc) -and @(Get-ChildItem -LiteralPath $nppSrc).Count -gt 0) {
            $nppDest = Join-Path $env:APPDATA "Notepad++"
            New-Item -ItemType Directory -Path $nppDest -Force -ErrorAction Stop | Out-Null
            Get-ChildItem -LiteralPath $nppSrc | Copy-Item -Destination $nppDest -Recurse -Force -ErrorAction Stop
            Write-VdTaskLog -SH $SH -Text "Restored Notepad++ settings." -Type "SUCCESS"
        }

        # Restore SSH Config
        $sshSrc = Join-Path $tempDir "SSH_Config\config"
        if (Test-Path -LiteralPath $sshSrc) {
            $sshDir = Join-Path $env:USERPROFILE ".ssh"
            New-Item -ItemType Directory -Path $sshDir -Force -ErrorAction Stop | Out-Null
            Copy-Item -LiteralPath $sshSrc -Destination (Join-Path $sshDir "config") -Force -ErrorAction Stop
            Write-VdTaskLog -SH $SH -Text "Restored SSH host configurations." -Type "SUCCESS"
        }

        # Optional VS Code Extension Reinstall (reject local .vsix files and check exit codes)
        $extFile = Join-Path $tempDir "vscode_extensions.txt"
        if (Test-Path -LiteralPath $extFile) {
            $codeCmd = Get-Command code -ErrorAction SilentlyContinue
            if ($codeCmd) {
                Write-VdTaskLog -SH $SH -Text "Reinstalling backed up VS Code extensions..." -Type "ACTION"
                $exts = @(Get-Content -LiteralPath $extFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
                foreach ($ext in $exts) {
                    if ($ext -match '\.vsix$' -or $ext -notmatch '^[A-Za-z0-9][A-Za-z0-9\-]*\.[A-Za-z0-9][A-Za-z0-9\-\.]*$') {
                        Write-VdTaskLog -SH $SH -Text "Skipped invalid extension id: $ext" -Type "WARN"
                        continue
                    }
                    Write-VdTaskLog -SH $SH -Text "Installing extension: $ext" -Type "INFO"
                    $r = Invoke-VdNative 'cmd.exe' @('/d', '/c', 'code', '--install-extension', $ext, '--force') 'UTF8'
                    if ($r.ExitCode -ne 0) {
                        Write-VdTaskLog -SH $SH -Text "Failed to install extension $ext (exit code $($r.ExitCode))" -Type "WARN"
                    }
                }
            }
        }

        Write-VdTaskLog -SH $SH -Text "AppData Developer Restore completed successfully!" -Type "SUCCESS"
        Show-VdTaskMessage -SH $SH -Text "Developer configurations restored successfully!" -Title "Restore Complete" -Buttons "OK" -Icon "Information"
    } catch {
        $safetyNote = if ($safetyDir -and (Test-Path -LiteralPath $safetyDir)) { " Previous files remain backed up at: $safetyDir" } else { "" }
        Write-VdTaskLog -SH $SH -Text "Restore failed: $($_.Exception.Message)$safetyNote" -Type "ERROR"
    } finally {
        if ($tempDir -and (Test-Path -LiteralPath $tempDir)) { Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Invoke-VdPrimeBoost {
    param($SH)
    $sysDrive = if ($env:SystemDrive) { "$($env:SystemDrive)\" } else { "C:\" }
    $uiChanged = $false
    try {
        Write-VdTaskLog -SH $SH -Text "[1/6] Creating System Restore Point..." -Type "ACTION"
        try {
            Enable-ComputerRestore -Drive $sysDrive -ErrorAction Stop
            $rpReg = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore"
            $seqBefore = (Get-ItemProperty -Path $rpReg -Name "LastSequenceNumber" -ErrorAction SilentlyContinue).LastSequenceNumber
            Checkpoint-Computer -Description "VDOWNS_PrimeBoost" -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop
            $seqAfter = (Get-ItemProperty -Path $rpReg -Name "LastSequenceNumber" -ErrorAction SilentlyContinue).LastSequenceNumber
            if ($null -ne $seqBefore -and $seqAfter -eq $seqBefore) {
                Write-VdTaskLog -SH $SH -Text "Restore Point skipped by Windows (a restore point was already created within the last 24 hours)." -Type "WARN"
            } else {
                Write-VdTaskLog -SH $SH -Text "System Restore Point created." -Type "SUCCESS"
            }
        } catch { Write-VdTaskLog -SH $SH -Text "Restore Point skipped: $($_.Exception.Message)" -Type "WARN" }

        Write-VdTaskLog -SH $SH -Text "[2/6] Disabling Windows Telemetry & Advertising ID..." -Type "ACTION"
        try {
            Save-VdTweakState "Disable Telemetry" @(@{ Svc = "DiagTrack" }, @{ Reg = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection"; Name = "AllowTelemetry" })
            Save-VdTweakState "Disable Ad ID" @(@{ Reg = "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo"; Name = "Enabled" })
            foreach ($k in @("HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection", "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo")) {
                if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force -ErrorAction Stop | Out-Null }
            }
            Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection" -Name "AllowTelemetry" -Value 0 -Type DWord -Force -ErrorAction Stop
            Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo" -Name "Enabled" -Value 0 -Type DWord -Force -ErrorAction Stop
            if (Get-Service -Name "DiagTrack" -ErrorAction SilentlyContinue) {
                Stop-Service -Name "DiagTrack" -Force -ErrorAction Stop
                Set-Service -Name "DiagTrack" -StartupType Disabled -ErrorAction Stop
            }
            Write-VdTaskLog -SH $SH -Text "Telemetry & Advertising ID disabled (snapshot saved for Revert)." -Type "SUCCESS"
        } catch { Write-VdTaskLog -SH $SH -Text "Telemetry step partially skipped: $($_.Exception.Message)" -Type "WARN" }

        Write-VdTaskLog -SH $SH -Text "[3/6] Disabling Xbox GameDVR background recording..." -Type "ACTION"
        try {
            Save-VdTweakState "Disable Game DVR" @(
                @{ Reg = "HKCU:\System\GameConfigStore"; Name = "GameDVR_Enabled" },
                @{ Reg = "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR"; Name = "AppCaptureEnabled" },
                @{ Reg = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR"; Name = "AllowGameDVR" }
            )
            foreach ($k in @("HKCU:\System\GameConfigStore", "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR", "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR")) {
                if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force -ErrorAction Stop | Out-Null }
            }
            Set-ItemProperty -Path "HKCU:\System\GameConfigStore" -Name "GameDVR_Enabled" -Value 0 -Type DWord -Force -ErrorAction Stop
            Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR" -Name "AppCaptureEnabled" -Value 0 -Type DWord -Force -ErrorAction Stop
            Set-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR" -Name "AllowGameDVR" -Value 0 -Type DWord -Force -ErrorAction Stop
            Write-VdTaskLog -SH $SH -Text "Game DVR disabled (snapshot saved for Revert)." -Type "SUCCESS"
        } catch { Write-VdTaskLog -SH $SH -Text "Game DVR step skipped: $($_.Exception.Message)" -Type "WARN" }

        Write-VdTaskLog -SH $SH -Text "[4/6] Disabling SysMain Superfetch..." -Type "ACTION"
        try {
            Save-VdTweakState "Disable SysMain" @(@{ Svc = "SysMain" })
            if (Get-Service -Name "SysMain" -ErrorAction SilentlyContinue) {
                Stop-Service -Name "SysMain" -Force -ErrorAction Stop
                Set-Service -Name "SysMain" -StartupType Disabled -ErrorAction Stop
            }
            Write-VdTaskLog -SH $SH -Text "SysMain disabled (snapshot saved for Revert)." -Type "SUCCESS"
        } catch { Write-VdTaskLog -SH $SH -Text "SysMain step skipped: $($_.Exception.Message)" -Type "WARN" }

        Write-VdTaskLog -SH $SH -Text "[5/6] Applying Dark Mode & Showing File Extensions..." -Type "ACTION"
        try {
            Save-VdTweakState "Dark Mode (System)" @(@{ Reg = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize"; Name = "SystemUsesLightTheme" })
            Save-VdTweakState "Dark Mode (Apps)" @(@{ Reg = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize"; Name = "AppsUseLightTheme" })
            Save-VdTweakState "Show File Extensions" @(@{ Reg = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "HideFileExt" })
            foreach ($k in @("HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize", "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced")) {
                if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force -ErrorAction Stop | Out-Null }
            }
            Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name "SystemUsesLightTheme" -Value 0 -Type DWord -Force -ErrorAction Stop
            Set-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Name "AppsUseLightTheme" -Value 0 -Type DWord -Force -ErrorAction Stop
            Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "HideFileExt" -Value 0 -Type DWord -Force -ErrorAction Stop
            $uiChanged = $true
            Write-VdTaskLog -SH $SH -Text "Dark Mode & File Extensions applied (snapshots saved for Revert)." -Type "SUCCESS"
        } catch { Write-VdTaskLog -SH $SH -Text "UI preferences step skipped: $($_.Exception.Message)" -Type "WARN" }

        Write-VdTaskLog -SH $SH -Text "[6/6] Safely purging Temporary File Caches..." -Type "ACTION"
        try {
            $cleanRes = Clear-VdTempDirectory -TempPath $env:TEMP
            Write-VdTaskLog -SH $SH -Text "Temp cleanup finished ($($cleanRes.Removed) removed, $($cleanRes.Skipped) skipped)." -Type "SUCCESS"
        } catch { Write-VdTaskLog -SH $SH -Text "Temp cleanup skipped: $($_.Exception.Message)" -Type "WARN" }

        if ($uiChanged) {
            Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 600
            if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) {
                try { Start-Process 'explorer.exe' -ErrorAction SilentlyContinue } catch { Write-Verbose "Explorer restart skipped." }
            }
        }

        Write-VdTaskLog -SH $SH -Text "Prime 1-Click Optimization finished. All tweak changes are reversible from System Tweaks." -Type "SUCCESS"
    } catch {
        Write-VdTaskLog -SH $SH -Text "Optimization error: $($_.Exception.Message)" -Type "ERROR"
    }
}
'@

# Completion watcher for background runspaces. Deliberately no closure: the tick handler and
# OnComplete run in the script's scope, so script functions (Write-AppLog, Get-UIElement, ...)
# resolve both in the compiled .exe and when the .ps1 is started with -File.
function Watch-Runspace {
    param($PS, $Handle, $Runspace, [scriptblock]$OnComplete, [string]$Label = 'Task')
    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(400)
    $entry = @{ Timer = $t; PS = $PS; Handle = $Handle; Runspace = $Runspace; OnComplete = $OnComplete; Label = $Label }
    $t.Tag = $entry
    [void]$script:ActiveTasks.Add($entry)
    $t.Add_Tick({
        $st = $this.Tag
        if (-not $st.Handle.IsCompleted) { return }
        $this.Stop()
        [void]$script:ActiveTasks.Remove($st)
        $result = $null
        try {
            try { $result = $st.PS.EndInvoke($st.Handle) } catch { Write-AppLog "Background task failed: $($_.Exception.Message)" "ERROR" }
            foreach ($e in @($st.PS.Streams.Error)) { Write-AppLog "Background task error: $($e.Exception.Message)" "ERROR" }
        } finally {
            try { $st.PS.Dispose() } catch { Write-Verbose "PS dispose skipped." }
            try { $st.Runspace.Close() } catch { Write-Verbose "Runspace close skipped." }
            try { $st.Runspace.Dispose() } catch { Write-Verbose "Runspace dispose skipped." }
        }
        if ($st.OnComplete) {
            try { & $st.OnComplete $result } catch { Write-AppLog "Completion handler failed: $($_.Exception.Message)" "ERROR" }
        }
    })
    $t.Start()
}

# Context handed to a task: the window (for its Dispatcher) and the controls it may update.
function New-VdTaskContext {
    param($ProgressBar, $ProgressText)
    [hashtable]::Synchronized(@{ Window = $window; LogBox = $logBox; ProgressBar = $ProgressBar; ProgressText = $ProgressText })
}

# Runs one function from the task library in a fresh runspace; OnComplete gets its output on
# the UI thread (see Watch-Runspace). The only place that creates runspaces.
function Start-VdTask {
    param([string]$Command, [hashtable]$Parameters = @{}, [scriptblock]$OnComplete)
    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    [void]$ps.AddScript((@($script:VdNativeLib, $script:TweakStateLib, $script:VdTasksLib) -join "`n"))
    [void]$ps.AddStatement().AddCommand($Command)
    foreach ($k in $Parameters.Keys) { [void]$ps.AddParameter($k, $Parameters[$k]) }
    $handle = $ps.BeginInvoke()
    Watch-Runspace -PS $ps -Handle $handle -Runspace $runspace -OnComplete $OnComplete -Label $Command
}

function Start-StreamingCommand {
    param(
        [string]$FileName,
        [string]$Arguments = '',
        [string[]]$ArgList = @(),
        [scriptblock]$OnComplete
    )
    Expand-AppLogDrawer
    $displayArgs = if ($ArgList -and $ArgList.Count -gt 0) { Format-VdNativeArgList $ArgList } else { $Arguments }
    $shown = if ($FileName -eq "powershell.exe" -and $displayArgs -match '-EncodedCommand') { "powershell.exe (script)" } else { "$FileName $displayArgs" }
    Write-AppLog $shown "CMD"
    $taskParams = @{ FileName = $FileName; Arguments = $Arguments; ArgList = $ArgList; SH = (New-VdTaskContext) }
    Start-VdTask 'Invoke-VdStream' $taskParams -OnComplete $OnComplete
}

function Start-PSStreamingCommand {
    param([string]$PSScript, [scriptblock]$OnComplete)
    $bytes = [System.Text.Encoding]::Unicode.GetBytes($PSScript)
    $encoded = [Convert]::ToBase64String($bytes)
    Start-StreamingCommand -FileName "powershell.exe" -ArgList @('-NonInteractive', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded) -OnComplete $OnComplete
}
# =============================================================================
# 6. NAVIGATION
# =============================================================================
if ($btnMenuInstall) { $btnMenuInstall.Add_Click({ Show-Page "install" }) }
if ($btnMenuTweaks)  { $btnMenuTweaks.Add_Click({ Show-Page "tweaks" }) }
if ($btnMenuConfig)  { $btnMenuConfig.Add_Click({ Show-Page "config" }) }
if ($btnMenuDebloat) { $btnMenuDebloat.Add_Click({ Show-Page "debloat" }) }
if ($btnMenuUpdates) { $btnMenuUpdates.Add_Click({ Show-Page "updates" }) }
if ($btnMenuBackup)  { $btnMenuBackup.Add_Click({ Show-Page "backup" }) }
if ($btnExit)        { $btnExit.Add_Click({ if ($window) { $window.Close() } }) }

if ($btnTabCurated) { $btnTabCurated.Add_Click({ Switch-AppTab "curated" }) }
if ($btnTabWinget)  { $btnTabWinget.Add_Click({ Switch-AppTab "winget" }) }
# =============================================================================
# 7. APP CENTER
# =============================================================================
$script:CustomAppsFile = Join-Path $env:LOCALAPPDATA "VDOWNS\custom-apps.json"
$script:ActiveCategory = "All"
$script:WingetBatchBusy = $false

function Update-AppSelectionState {
    $count = @($script:InstallList | Where-Object { $_.Check.IsChecked -eq $true }).Count
    $suffix = if ($count -gt 0) { " ($count)" } else { "" }
    if ($btnInstall) { $btnInstall.Content = "Install Selected$suffix" }
    if ($btnUninstall) { $btnUninstall.Content = "Uninstall Selected$suffix" }
}

function Update-AppFilter {
    $query = if ($searchBox) { $searchBox.Text.Trim().ToLowerInvariant() } else { "" }
    $catVisible = @{}
    foreach ($item in $script:InstallList) {
        $inCategory = ($script:ActiveCategory -eq "All") -or ($item.Category -eq $script:ActiveCategory)
        $descStr = if ($item.Desc) { "$($item.Desc)".ToLowerInvariant() } else { "" }
        $hit = ($query.Length -eq 0) -or $item.Name.ToLowerInvariant().Contains($query) -or "$($item.Id)".ToLowerInvariant().Contains($query) -or $descStr.Contains($query)
        $vis = if ($inCategory -and $hit) { "Visible" } else { "Collapsed" }
        $item.Card.Visibility = $vis
        if ($vis -eq "Visible") { $catVisible[$item.Category] = $true }
    }
    if ($script:CategorySections) {
        foreach ($name in $script:CategorySections.Keys) {
            $sec = $script:CategorySections[$name]
            $vis = if ($catVisible.ContainsKey($name)) { "Visible" } else { "Collapsed" }
            $sec.Header.Visibility = $vis
            $sec.Panel.Visibility = $vis
        }
    }
}

function Initialize-AppCatalog {
    if ($appContainer) { $appContainer.Children.Clear() }
    $script:InstallList.Clear()
    $chipPanel = Get-UIElement "filterChipsPanel"
    if ($chipPanel) { $chipPanel.Children.Clear() }

    try {
        $jsonPath = Join-Path $ScriptPath "apps.json"
        if (-not (Test-Path -LiteralPath $jsonPath)) {
            $parentDir = Split-Path $ScriptPath -Parent
            if ($parentDir) { $jsonPath = Join-Path $parentDir "apps.json" }
        }
        $jsonContent = $null
        $diskCorrupt = $false
        if (Test-Path -LiteralPath $jsonPath) {
            try {
                $jsonContent = Get-Content -LiteralPath $jsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
            } catch {
                $diskCorrupt = $true
                $bakPath = "$jsonPath.corrupt.$(Get-Date -Format 'yyyyMMdd_HHmmss').bak"
                try {
                    Copy-Item -LiteralPath $jsonPath -Destination $bakPath -Force -ErrorAction Stop
                    Write-AppLog "apps.json on disk is corrupted; preserved backup at $bakPath and loaded built-in catalog." "WARN"
                } catch {
                    Write-AppLog "apps.json on disk is corrupted (backup failed: $($_.Exception.Message)); loaded built-in catalog without overwriting disk file." "WARN"
                }
            }
        }
        if (-not $jsonContent) {
            $jsonContent = $script:DefaultAppsJson | ConvertFrom-Json
            if (-not $diskCorrupt) {
                Write-AppLog "apps.json not found on disk. Initializing embedded catalog..." "INFO"
                try {
                    $targetSave = Join-Path $ScriptPath "apps.json"
                    Set-Content -LiteralPath $targetSave -Value $script:DefaultAppsJson -Encoding UTF8 -Force -ErrorAction Stop
                    Write-AppLog "Restored default apps.json to: $targetSave" "SUCCESS"
                } catch { Write-AppLog "Could not write apps.json (using the built-in catalog): $($_.Exception.Message)" "WARN" }
            }
        }

        # Merge user custom apps stored outside the app folder so upgrades never wipe them
        if (Test-Path -LiteralPath $script:CustomAppsFile) {
            try {
                $customJson = Get-Content -LiteralPath $script:CustomAppsFile -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($cCat in $customJson.PSObject.Properties.Name) {
                    $entries = @($customJson.$cCat)
                    if ($jsonContent.PSObject.Properties.Name -contains $cCat) {
                        $existingIds = @($jsonContent.$cCat | ForEach-Object { "$($_.Id)".ToLowerInvariant() })
                        $toAdd = @($entries | Where-Object { $existingIds -notcontains "$($_.Id)".ToLowerInvariant() })
                        if ($toAdd.Count -gt 0) { $jsonContent.$cCat = @($jsonContent.$cCat) + $toAdd }
                    } else {
                        $jsonContent | Add-Member -MemberType NoteProperty -Name $cCat -Value $entries
                    }
                }
            } catch {
                Write-AppLog "Could not load custom apps from $($script:CustomAppsFile): $($_.Exception.Message)" "WARN"
            }
        }

        if ($jsonContent) {
            $script:CatalogCategories = @($jsonContent.PSObject.Properties.Name)
            $script:CategorySections = [ordered]@{}

            foreach ($categoryName in $jsonContent.PSObject.Properties.Name) {
                $catHeader = New-Object System.Windows.Controls.TextBlock
                $catHeader.Text = $categoryName
                $catHeader.FontSize = 16
                $catHeader.FontWeight = "Bold"
                $catHeader.Foreground = $accentBrush
                $catHeader.Margin = [System.Windows.Thickness]::new(5, 20, 0, 8)
                [void]$appContainer.Children.Add($catHeader)

                $wrapPanel = New-Object System.Windows.Controls.WrapPanel
                $apps = @($jsonContent.$categoryName)

                foreach ($app in $apps) {
                    $appId = "$($app.Id)".Trim()
                    if (-not (Test-VdWingetPackageId $appId)) {
                        Write-AppLog "Skipped catalog entry '$($app.Name)' with invalid Winget ID '$appId'." "WARN"
                        continue
                    }

                    $card = New-Object System.Windows.Controls.Border
                    $card.CornerRadius = [System.Windows.CornerRadius]::new(8)
                    $card.Background = $surfaceBrush
                    $card.BorderBrush = $borderBrush
                    $card.BorderThickness = [System.Windows.Thickness]::new(1)
                    $card.Margin = [System.Windows.Thickness]::new(4)
                    $card.Padding = [System.Windows.Thickness]::new(12, 10, 12, 10)
                    $card.Width = 220
                    $card.Cursor = [System.Windows.Input.Cursors]::Hand

                    $cb = New-Object System.Windows.Controls.CheckBox
                    $cb.Foreground = $textBrush
                    $cb.FontSize = 13
                    $cb.VerticalContentAlignment = "Top"

                    $cbContent = New-Object System.Windows.Controls.StackPanel
                    $nameText = New-Object System.Windows.Controls.TextBlock
                    $nameText.Text = $app.Name
                    $nameText.FontWeight = "SemiBold"
                    $nameText.FontSize = 13

                    $descVal = if ($app.Desc) { "$($app.Desc)" } else { $appId }
                    $descText = New-Object System.Windows.Controls.TextBlock
                    $descText.Text = $descVal
                    $descText.ToolTip = "$($app.Name) ($appId)`n$descVal"
                    $descText.Foreground = $textDimBrush
                    $descText.FontSize = 11
                    $descText.Margin = [System.Windows.Thickness]::new(0, 2, 0, 0)
                    $descText.TextTrimming = "CharacterEllipsis"

                    [void]$cbContent.Children.Add($nameText)
                    [void]$cbContent.Children.Add($descText)

                    if ($app.Url) {
                        $urlBtn = New-Object System.Windows.Controls.Button
                        $urlBtn.Content = "🌐 Web / GitHub"
                        $urlBtn.Foreground = $accentBrush
                        $urlBtn.Background = [System.Windows.Media.Brushes]::Transparent
                        $urlBtn.BorderThickness = [System.Windows.Thickness]::new(0)
                        $urlBtn.FontSize = 10
                        $urlBtn.Cursor = [System.Windows.Input.Cursors]::Hand
                        $urlBtn.HorizontalAlignment = "Left"
                        $urlBtn.Margin = [System.Windows.Thickness]::new(0, 4, 0, 0)
                        $urlBtn.Tag = "$($app.Url)"
                        $urlBtn.Add_Click({
                            $u = "$($this.Tag)"
                            if (Test-VdHttpUrl $u) { try { Start-Process -FilePath $u } catch { Write-AppLog "Could not open $u : $($_.Exception.Message)" "WARN" } }
                            else { Write-AppLog "Blocked non-web link: $u" "WARN" }
                        })
                        [void]$cbContent.Children.Add($urlBtn)
                    }

                    $cb.Content = $cbContent
                    $card.Child = $cb

                    $card.Add_MouseEnter({ $this.Background = $hoverBrush })
                    $card.Add_MouseLeave({ $this.Background = $surfaceBrush })

                    $cb.Add_Checked({ $this.Parent.BorderBrush = $accentBrush; Update-AppSelectionState })
                    $cb.Add_Unchecked({ $this.Parent.BorderBrush = $borderBrush; Update-AppSelectionState })

                    $appSource = if ($app.PSObject.Properties.Name -contains 'Source' -and $app.Source) { "$($app.Source)" } else { "" }
                    [void]$wrapPanel.Children.Add($card)
                    [void]$script:InstallList.Add(@{
                        Check = $cb; Id = $appId; Name = "$($app.Name)"; Desc = $descVal; Source = $appSource
                        Card = $card; WrapPanel = $wrapPanel; Category = $categoryName
                    })
                }
                [void]$appContainer.Children.Add($wrapPanel)
                $script:CategorySections[$categoryName] = @{ Header = $catHeader; Panel = $wrapPanel }
            }
        } else {
            Write-AppLog "apps.json not found at: $jsonPath" "ERROR"
        }
    } catch {
        Write-AppLog "Failed to load apps.json: $($_.Exception.Message)" "ERROR"
    }

    # Dynamic catalog counts in tab header, placeholder and filter chips
    $totalApps = $script:InstallList.Count
    if ($btnTabCurated) { $btnTabCurated.Content = "📦 Curated Catalog ($totalApps Apps)" }
    if ($searchPlaceholder) { $searchPlaceholder.Text = "  🔍  Search $totalApps software packages by name, keyword, or Winget ID..." }

    if ($chipPanel -and $script:CategorySections) {
        $chipStyle = try { $window.FindResource("SubTabBtn") } catch { $null }
        foreach ($chipName in @("All") + @($script:CategorySections.Keys)) {
            $chip = New-Object System.Windows.Controls.Button
            $chip.Content = if ($chipName -eq "All") { "All ($totalApps)" } else { "$chipName ($(@($script:InstallList | Where-Object { $_.Category -eq $chipName }).Count))" }
            if ($chipStyle) { $chip.Style = $chipStyle }
            $chip.Uid = $chipName
            if ($chipName -eq $script:ActiveCategory) { $chip.Tag = "Active" }
            $chip.Add_Click({
                $script:ActiveCategory = $this.Uid
                foreach ($c in (Get-UIElement "filterChipsPanel").Children) { $c.Tag = if ($c.Uid -eq $script:ActiveCategory) { "Active" } else { $null } }
                Update-AppFilter
            })
            [void]$chipPanel.Children.Add($chip)
        }
    }
    Update-AppFilter
    Update-AppSelectionState
}

Initialize-AppCatalog

# Select All / Deselect All for App Center
if ($btnAppSelectAll) { $btnAppSelectAll.Add_Click({ foreach ($item in $script:InstallList) { if ($item.Card.Visibility -ne "Collapsed") { $item.Check.IsChecked = $true } }; Update-AppSelectionState }) }
if ($btnAppDeselectAll) { $btnAppDeselectAll.Add_Click({ foreach ($item in $script:InstallList) { $item.Check.IsChecked = $false }; Update-AppSelectionState }) }

if ($searchBox) {
    $searchBox.Add_TextChanged({
        if ($searchPlaceholder) {
            $searchPlaceholder.Visibility = if ($searchBox.Text.Length -gt 0) { "Collapsed" } else { "Visible" }
        }
        Update-AppFilter
    })
}

# INSTALL / UNINSTALL selected catalog apps (background task)
function Start-AppBatch {
    param([ValidateSet('install', 'uninstall')][string]$Action)
    if ($script:WingetBatchBusy) {
        [System.Windows.MessageBox]::Show("Another Winget operation is already running. Wait for it to finish.", "Busy", "OK", "Information")
        return
    }
    if (-not (Test-WingetAvailable)) { return }
    $selected = @($script:InstallList | Where-Object { $_.Check.IsChecked -eq $true -and -not [string]::IsNullOrWhiteSpace($_.Id) })
    if ($selected.Count -eq 0) {
        [System.Windows.MessageBox]::Show("No applications selected.", "Info", "OK", "Information")
        return
    }
    if ($Action -eq 'uninstall') {
        $preview = @($selected | Select-Object -First 12 | ForEach-Object { " - $($_.Name) ($($_.Id))" })
        $more = if ($selected.Count -gt 12) { "`n ... and $($selected.Count - 12) more" } else { "" }
        $hiddenCount = @($selected | Where-Object { $_.Card.Visibility -eq "Collapsed" }).Count
        $hiddenNote = if ($hiddenCount -gt 0) { "`n(Includes $hiddenCount app(s) currently hidden by category/search filter.)" } else { "" }
        $msg = "The following $($selected.Count) app(s) will be REMOVED:`n$($preview -join "`n")$more$hiddenNote`n`nContinue?"
        $result = [System.Windows.MessageBox]::Show($msg, "Confirm Uninstall", "YesNo", "Warning")
        if ($result -ne [System.Windows.MessageBoxResult]::Yes) { return }
    }

    $script:WingetBatchBusy = $true
    if ($btnInstall) { $btnInstall.IsEnabled = $false }
    if ($btnUninstall) { $btnUninstall.IsEnabled = $false }
    $panel = Get-UIElement "progressPanel"; if ($panel) { $panel.Visibility = "Visible" }
    $bar = Get-UIElement "progressBar"; if ($bar) { $bar.Value = 0 }

    $apps = @(foreach ($s in $selected) { @{ Id = $s.Id; Name = $s.Name; Source = $s.Source } })
    $ctx = New-VdTaskContext -ProgressBar $bar -ProgressText (Get-UIElement "progressText")
    Start-VdTask 'Invoke-VdWingetBatch' @{ Apps = $apps; Action = $Action; SH = $ctx } -OnComplete {
        $script:WingetBatchBusy = $false
        if ($btnInstall) { $btnInstall.IsEnabled = $true }
        if ($btnUninstall) { $btnUninstall.IsEnabled = $true }
    }
    Write-AppLog "$(if ($Action -eq 'install') { 'Installation' } else { 'Uninstallation' }) started for $($apps.Count) apps..." "ACTION"
}

if ($btnInstall)   { $btnInstall.Add_Click({ Start-AppBatch 'install' }) }
if ($btnUninstall) { $btnUninstall.Add_Click({ Start-AppBatch 'uninstall' }) }
# =============================================================================
# 8. WINGET MANAGER MODULE
# =============================================================================
$script:WingetQuerySeq = 0

function Set-WingetBusy([string]$Message) {
    $panel = Get-UIElement "wingetProgressPanel"
    $txt = Get-UIElement "wingetProgressText"
    if ($Message) {
        if ($txt) { $txt.Text = $Message }
        if ($panel) { $panel.Visibility = "Visible" }
    } elseif ($panel) { $panel.Visibility = "Collapsed" }
}

function Show-WingetPackageList {
    param([array]$Items, [ValidateSet('list', 'search')][string]$Kind = 'list')
    if (-not $wingetResultsContainer) { return }
    $wingetResultsContainer.Children.Clear()
    [void]$script:WingetList.Clear()

    $wrapPanel = New-Object System.Windows.Controls.WrapPanel

    foreach ($item in @($Items | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace($_.Id) })) {
        $pkgId = "$($item.Id)".Trim()
        $isTruncated = $pkgId.EndsWith([string][char]0x2026)
        $isLocalOnly = ($Kind -eq 'list') -and ([string]::IsNullOrWhiteSpace($item.Source) -or $pkgId -match '^(ARP|MSIX)\\')

        $card = New-Object System.Windows.Controls.Border
        $card.CornerRadius = [System.Windows.CornerRadius]::new(8)
        $card.Background = $surfaceBrush
        $card.BorderBrush = $borderBrush
        $card.BorderThickness = [System.Windows.Thickness]::new(1)
        $card.Margin = [System.Windows.Thickness]::new(4)
        $card.Padding = [System.Windows.Thickness]::new(12, 10, 12, 10)
        $card.Width = 280
        $card.Cursor = [System.Windows.Input.Cursors]::Hand

        $cbContent = New-Object System.Windows.Controls.StackPanel

        $nameText = New-Object System.Windows.Controls.TextBlock
        $nameText.Text = $item.Name
        $nameText.FontWeight = "SemiBold"
        $nameText.FontSize = 13
        $nameText.TextTrimming = "CharacterEllipsis"

        $idText = New-Object System.Windows.Controls.TextBlock
        $idText.Text = "ID: $pkgId"
        $idText.ToolTip = $pkgId
        $idText.Foreground = $accentBrush
        $idText.FontSize = 11
        $idText.Margin = [System.Windows.Thickness]::new(0, 2, 0, 0)
        $idText.TextTrimming = "CharacterEllipsis"

        $verText = New-Object System.Windows.Controls.TextBlock
        $verText.Text = "Version: $(if ($item.Version) { $item.Version } else { 'N/A' }) | Source: $(if ($item.Source) { $item.Source } else { 'Local' })"
        $verText.Foreground = $textDimBrush
        $verText.FontSize = 10
        $verText.Margin = [System.Windows.Thickness]::new(0, 2, 0, 0)

        [void]$cbContent.Children.Add($nameText)
        [void]$cbContent.Children.Add($idText)
        [void]$cbContent.Children.Add($verText)

        # Quick Action Buttons per card
        $btnGrid = New-Object System.Windows.Controls.Grid
        $btnGrid.Margin = [System.Windows.Thickness]::new(0, 8, 0, 2)
        $cDef1 = New-Object System.Windows.Controls.ColumnDefinition
        $cDef1.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
        $cDefSep = New-Object System.Windows.Controls.ColumnDefinition
        $cDefSep.Width = New-Object System.Windows.GridLength(6, [System.Windows.GridUnitType]::Pixel)
        $cDef2 = New-Object System.Windows.Controls.ColumnDefinition
        $cDef2.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
        [void]$btnGrid.ColumnDefinitions.Add($cDef1)
        [void]$btnGrid.ColumnDefinitions.Add($cDefSep)
        [void]$btnGrid.ColumnDefinitions.Add($cDef2)

        $roundedStyle = try { $window.FindResource("RoundedBtn") } catch { $null }

        $instCardBtn = New-Object System.Windows.Controls.Button
        $instCardBtn.Content = "Install"
        $instCardBtn.Background = $successBrush
        $instCardBtn.Foreground = [System.Windows.Media.Brushes]::White
        $instCardBtn.FontSize = 11
        $instCardBtn.Padding = [System.Windows.Thickness]::new(0, 5, 0, 5)
        $instCardBtn.Cursor = [System.Windows.Input.Cursors]::Hand
        if ($roundedStyle) { $instCardBtn.Style = $roundedStyle }
        if ($isLocalOnly -or $isTruncated) {
            $instCardBtn.IsEnabled = $false
            $instCardBtn.ToolTip = if ($isTruncated) { "Package ID was truncated by winget output; search by name for the full ID." } else { "Local (non-winget) package cannot be installed via winget." }
        }
        [System.Windows.Controls.Grid]::SetColumn($instCardBtn, 0)

        $uninstCardBtn = New-Object System.Windows.Controls.Button
        $uninstCardBtn.Content = "Uninstall"
        $uninstCardBtn.Background = $dangerBrush
        $uninstCardBtn.Foreground = [System.Windows.Media.Brushes]::White
        $uninstCardBtn.FontSize = 11
        $uninstCardBtn.Padding = [System.Windows.Thickness]::new(0, 5, 0, 5)
        $uninstCardBtn.Cursor = [System.Windows.Input.Cursors]::Hand
        if ($roundedStyle) { $uninstCardBtn.Style = $roundedStyle }
        if ($Kind -eq 'search' -or $isTruncated) {
            $uninstCardBtn.IsEnabled = $false
            $uninstCardBtn.ToolTip = if ($isTruncated) { "Package ID was truncated by winget output." } else { "Scan Installed packages to uninstall." }
        }
        [System.Windows.Controls.Grid]::SetColumn($uninstCardBtn, 2)

        [void]$btnGrid.Children.Add($instCardBtn)
        [void]$btnGrid.Children.Add($uninstCardBtn)
        [void]$cbContent.Children.Add($btnGrid)

        $instCardBtn.Tag = @{ Id = $pkgId; Name = "$($item.Name)" }
        $uninstCardBtn.Tag = $instCardBtn.Tag

        $instCardBtn.Add_Click({
            $pkg = $this.Tag
            if (-not (Test-WingetAvailable)) { return }
            if (-not (Test-VdWingetPackageId $pkg.Id)) { Write-AppLog "Refusing unexpected package id: $($pkg.Id)" "ERROR"; return }
            Write-AppLog "Installing package: $($pkg.Name) ($($pkg.Id))..." "ACTION"
            Start-StreamingCommand -FileName "winget" -ArgList @('install', '--id', $pkg.Id, '-e', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
        })

        $uninstCardBtn.Add_Click({
            $pkg = $this.Tag
            if (-not (Test-WingetAvailable)) { return }
            if ([string]::IsNullOrWhiteSpace($pkg.Id) -or $pkg.Id -match '[\x00-\x1F\x7F"]' -or $pkg.Id.StartsWith('-') -or $pkg.Id.EndsWith('\')) {
                Write-AppLog "Refusing unexpected package id: $($pkg.Id)" "ERROR"; return
            }
            $res = [System.Windows.MessageBox]::Show("Uninstall $($pkg.Name)?`n($($pkg.Id))", "Confirm Uninstall", "YesNo", "Warning")
            if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }
            Write-AppLog "Uninstalling package: $($pkg.Name) ($($pkg.Id))..." "WARN"
            Start-StreamingCommand -FileName "winget" -ArgList @('uninstall', '--id', $pkg.Id, '-e', '--silent', '--accept-source-agreements', '--disable-interactivity', '--force')
        })

        $card.Child = $cbContent
        $card.Add_MouseEnter({ $this.Background = $hoverBrush; $this.BorderBrush = $accentBrush })
        $card.Add_MouseLeave({ $this.Background = $surfaceBrush; $this.BorderBrush = $borderBrush })

        [void]$wrapPanel.Children.Add($card)
        [void]$script:WingetList.Add(@{ Id = $pkgId; Name = "$($item.Name)"; Card = $card })
    }
    [void]$wingetResultsContainer.Children.Add($wrapPanel)
}

# Search Installed Filter (culture-invariant so Turkish Windows I/i matches properly) + Enter for online search
if ($wingetSearchBox) {
    $wingetSearchBox.Add_TextChanged({
        $query = $wingetSearchBox.Text.ToLowerInvariant()
        if ($wingetSearchPlaceholder) {
            $wingetSearchPlaceholder.Visibility = if ($query.Length -gt 0) { "Collapsed" } else { "Visible" }
        }
        foreach ($item in $script:WingetList) {
            $visible = ($query.Length -eq 0) -or ($item.Name.ToLowerInvariant().Contains($query)) -or ($item.Id.ToLowerInvariant().Contains($query))
            $item.Card.Visibility = if ($visible) { "Visible" } else { "Collapsed" }
        }
    })
    $wingetSearchBox.Add_KeyDown({
        param($s, $e)
        $null = $s
        if ($e.Key -eq [System.Windows.Input.Key]::Return -and $btnWingetSearch -and $btnWingetSearch.IsEnabled) {
            $q = $wingetSearchBox.Text.Trim()
            if ($q.Length -gt 0) { Start-WingetQuery 'search' $q }
        }
    })
}

# Scan installed packages / search the repository (background task, guarded against concurrent clicks)
function Start-WingetQuery {
    param([ValidateSet('list', 'search')][string]$Kind, [string]$Query)
    if (-not (Test-WingetAvailable)) { return }
    $script:WingetQuerySeq++
    $script:LastWingetQueryKind = $Kind
    if ($btnScanWingetInstalled) { $btnScanWingetInstalled.IsEnabled = $false }
    if ($btnWingetSearch) { $btnWingetSearch.IsEnabled = $false }
    $window.Cursor = [System.Windows.Input.Cursors]::Wait
    if ($Kind -eq 'list') {
        Write-AppLog "Scanning installed packages via Winget..." "ACTION"
        Set-WingetBusy "Scanning installed packages..."
    } else {
        Write-AppLog "Searching online Winget repository for: $Query..." "ACTION"
        Set-WingetBusy "Searching the Winget repository for '$Query'..."
    }
    Start-VdTask 'Invoke-VdWingetQuery' @{ Kind = $Kind; Query = $Query; SH = (New-VdTaskContext) } -OnComplete {
        param($result)
        $results = @($result | Where-Object { $_ })
        $window.Cursor = [System.Windows.Input.Cursors]::Arrow
        if ($btnScanWingetInstalled) { $btnScanWingetInstalled.IsEnabled = $true }
        if ($btnWingetSearch) { $btnWingetSearch.IsEnabled = $true }
        Set-WingetBusy $null
        Show-WingetPackageList -Items $results -Kind $script:LastWingetQueryKind
        if ($script:LastWingetQueryKind -eq 'list') {
            Write-AppLog "Winget Scan complete: $($results.Count) packages found." "SUCCESS"
        } else {
            Write-AppLog "Winget Online Search complete: $($results.Count) matching packages found." "SUCCESS"
        }
    }
}

if ($btnScanWingetInstalled) { $btnScanWingetInstalled.Add_Click({ Start-WingetQuery 'list' }) }

if ($btnWingetSearch) {
    $btnWingetSearch.Add_Click({
        $query = $wingetSearchBox.Text.Trim()
        if ($query.Length -eq 0) {
            [System.Windows.MessageBox]::Show("Please enter a keyword to search online repo.", "Info", "OK", "Information")
            return
        }
        Start-WingetQuery 'search' $query
    })
}

# Upgrade All Installed Winget Packages
if ($btnWingetUpgradeAll) {
    $btnWingetUpgradeAll.Add_Click({
        if (-not (Test-WingetAvailable)) { return }
        $res = [System.Windows.MessageBox]::Show("Upgrade all installed Winget applications to their latest available versions?", "Upgrade All Apps", "YesNo", "Question")
        if ($res -ne "Yes") { return }
        $btnWingetUpgradeAll.IsEnabled = $false
        Write-AppLog "Starting bulk upgrade of all installed packages via Winget..." "ACTION"
        Start-StreamingCommand -FileName "winget" -ArgList @('upgrade', '--all', '--silent', '--include-unknown', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity') -OnComplete {
            if ($btnWingetUpgradeAll) { $btnWingetUpgradeAll.IsEnabled = $true }
        }
    })
}
# =============================================================================
# 9. SYSTEM TWEAKS
# =============================================================================
function Add-TweakGroup {
    param([string]$Title, [array]$Tweaks, [string]$Color = "#58A6FF")

    $group = New-Object System.Windows.Controls.Border
    $group.CornerRadius = [System.Windows.CornerRadius]::new(10)
    $group.Background = $surfaceBrush
    $group.BorderBrush = $borderBrush
    $group.BorderThickness = [System.Windows.Thickness]::new(1)
    $group.Padding = [System.Windows.Thickness]::new(18, 14, 18, 16)
    $group.Margin = [System.Windows.Thickness]::new(5)
    $group.MinWidth = 320
    $group.MaxWidth = 420

    $innerStack = New-Object System.Windows.Controls.StackPanel

    $headerText = New-Object System.Windows.Controls.TextBlock
    $headerText.Text = $Title
    $headerText.FontSize = 16
    $headerText.FontWeight = "Bold"
    $headerText.Foreground = Get-VdBrush $Color
    $headerText.Margin = [System.Windows.Thickness]::new(0, 0, 0, 12)
    [void]$innerStack.Children.Add($headerText)

    $sep = New-Object System.Windows.Controls.Border
    $sep.Height = 1
    $sep.Background = $borderBrush
    $sep.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
    [void]$innerStack.Children.Add($sep)

    $snapNames = @()
    if (Test-Path -LiteralPath "HKCU:\Software\VDOWNS\TweakState") {
        try { $snapNames = @((Get-Item -LiteralPath "HKCU:\Software\VDOWNS\TweakState").GetValueNames()) } catch { $snapNames = @() }
    }

    foreach ($t in $Tweaks) {
        $hasSnap = ($snapNames -contains $t.Name)
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Content = if ($hasSnap) { "$($t.Name)  [Snapshot saved]" } else { $t.Name }
        if ($t.Desc) { $cb.ToolTip = $t.Desc }
        $cb.Foreground = $textBrush
        $cb.FontSize = 13
        $cb.Margin = [System.Windows.Thickness]::new(0, 5, 0, 5)
        $cb.Cursor = [System.Windows.Input.Cursors]::Hand
        [void]$innerStack.Children.Add($cb)
        $needsExp = if ($t.ContainsKey('NeedsExplorerRestart')) { [bool]$t.NeedsExplorerRestart } else { $false }
        [void]$script:TweakList.Add(@{
            Check = $cb; Do = $t.Do; Undo = $t.Undo; Name = $t.Name; Tag = $t.Tag
            State = $t.State; NeedsExplorerRestart = $needsExp; Desc = $t.Desc
        })
    }

    $group.Child = $innerStack
    if ($tweakContainer) { [void]$tweakContainer.Children.Add($group) }
}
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
Add-TweakGroup -Title "Essential Privacy" -Tweaks $essentialTweaks -Color "#F85149"
Add-TweakGroup -Title "Interface Explorer" -Tweaks $uiTweaks -Color "#58A6FF"
Add-TweakGroup -Title "Performance Power" -Tweaks $perfTweaks -Color "#3FB950"

function Update-TweakSnapshotBadge {
    $snapNames = @()
    if (Test-Path -LiteralPath "HKCU:\Software\VDOWNS\TweakState") {
        try { $snapNames = @((Get-Item -LiteralPath "HKCU:\Software\VDOWNS\TweakState").GetValueNames()) } catch { $snapNames = @() }
    }
    foreach ($t in $script:TweakList) {
        if ($t.Check) {
            $t.Check.Content = if ($snapNames -contains $t.Name) { "$($t.Name)  [Snapshot saved]" } else { $t.Name }
        }
    }
}

# Apply / revert the selected tweaks (background task; see Invoke-VdTweakBatch)
function Start-TweakBatch {
    param([ValidateSet('Apply', 'Revert')][string]$Mode)
    $selected = @($script:TweakList | Where-Object { $_.Check.IsChecked })
    if ($selected.Count -eq 0) {
        [System.Windows.MessageBox]::Show("No tweaks selected$(if ($Mode -eq 'Revert') { ' to revert' }).", "Info", "OK", "Information")
        return
    }
    $needsExp = @($selected | Where-Object { $_.NeedsExplorerRestart }).Count -gt 0
    $expNote = if ($needsExp) { "`nWindows Explorer will briefly restart to apply UI changes." } else { "" }
    $verbTitle = if ($Mode -eq 'Apply') { 'Apply Tweaks' } else { 'Revert Tweaks' }
    $confirm = [System.Windows.MessageBox]::Show(
        "$(if ($Mode -eq 'Apply') { 'Apply' } else { 'Revert' }) $($selected.Count) selected tweak(s)?$expNote",
        $verbTitle, "YesNo", "Question")
    if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }

    Write-AppLog "$(if ($Mode -eq 'Apply') { 'Applying' } else { 'Reverting' }) $($selected.Count) selected tweaks asynchronously..." $(if ($Mode -eq 'Apply') { 'ACTION' } else { 'WARN' })
    $window.Cursor = [System.Windows.Input.Cursors]::Wait
    $btnApplyTweaks.IsEnabled = $false
    $btnRevertTweaks.IsEnabled = $false
    if ($btnPrimeBoost) { $btnPrimeBoost.IsEnabled = $false }

    $script:LastTweakBatchTotal = $selected.Count
    $script:LastTweakBatchMode = $Mode
    $tweakData = @(foreach ($t in $selected) {
        @{
            Name                 = $t.Name
            ScriptStr            = $(if ($Mode -eq 'Apply') { $t.Do.ToString() } else { $t.Undo.ToString() })
            State                = $t.State
            NeedsExplorerRestart = [bool]$t.NeedsExplorerRestart
        }
    })
    Start-VdTask 'Invoke-VdTweakBatch' @{ Tweaks = $tweakData; Mode = $Mode; SH = (New-VdTaskContext) } -OnComplete {
        param($result)
        $count = @($result) | Select-Object -Last 1
        if ($null -eq $count) { $count = 0 }
        $total = $script:LastTweakBatchTotal
        $mode = $script:LastTweakBatchMode
        Complete-TweakBatch
        $lvl = if ($count -eq $total -and $total -gt 0) { 'SUCCESS' } elseif ($count -gt 0) { 'WARN' } else { 'ERROR' }
        $verb = if ($mode -eq 'Apply') { 'applied' } else { 'reverted' }
        Write-AppLog "Tweak batch finished ($count/$total $verb)." $lvl
    }
}

function Complete-TweakBatch {
    $window.Cursor = [System.Windows.Input.Cursors]::Arrow
    $btnApplyTweaks.IsEnabled = $true
    $btnRevertTweaks.IsEnabled = $true
    if ($btnPrimeBoost) { $btnPrimeBoost.IsEnabled = $true }
    Update-TweakSnapshotBadge
    Update-HealthScoreUI
}

$btnApplyTweaks.Add_Click({ Start-TweakBatch 'Apply' })
$btnRevertTweaks.Add_Click({ Start-TweakBatch 'Revert' })
# =============================================================================
# 10. FEATURES & CONFIGURATION
# =============================================================================
$script:IsWindowsHomeEdition = $false
try {
    $edId = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -Name "EditionID" -ErrorAction SilentlyContinue).EditionID
    if ($edId -match 'Core') { $script:IsWindowsHomeEdition = $true }
} catch { Write-Verbose "Edition check skipped." }

function Add-FeatureCard {
    param([string]$Name, [string]$WinName, [string]$Description, [bool]$RequiresPro = $false)

    $card = New-Object System.Windows.Controls.Border
    $card.CornerRadius = [System.Windows.CornerRadius]::new(8)
    $card.Background = $surfaceBrush
    $card.BorderBrush = $borderBrush
    $card.BorderThickness = [System.Windows.Thickness]::new(1)
    $card.Padding = [System.Windows.Thickness]::new(18, 14, 18, 14)
    $card.Margin = [System.Windows.Thickness]::new(0, 5, 0, 5)

    $dockPanel = New-Object System.Windows.Controls.DockPanel

    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.VerticalAlignment = "Center"
    $cb.Margin = [System.Windows.Thickness]::new(0, 0, 15, 0)
    $unsupported = $RequiresPro -and $script:IsWindowsHomeEdition
    if ($unsupported) {
        $cb.IsEnabled = $false
        $cb.ToolTip = "Requires Windows Pro, Enterprise, or Education edition."
    }
    [System.Windows.Controls.DockPanel]::SetDock($cb, "Right")

    $info = New-Object System.Windows.Controls.StackPanel
    $nameText = New-Object System.Windows.Controls.TextBlock
    $nameText.Text = if ($unsupported) { "$Name (Unavailable on Home edition)" } else { $Name }
    $nameText.FontSize = 15
    $nameText.FontWeight = "SemiBold"
    $nameText.Foreground = if ($unsupported) { $textDimBrush } else { $textBrush }
    $descText = New-Object System.Windows.Controls.TextBlock
    $descText.Text = $Description
    $descText.FontSize = 12
    $descText.Foreground = $textDimBrush
    $descText.Margin = [System.Windows.Thickness]::new(0, 3, 0, 0)
    [void]$info.Children.Add($nameText)
    [void]$info.Children.Add($descText)

    [void]$dockPanel.Children.Add($cb)
    [void]$dockPanel.Children.Add($info)
    $card.Child = $dockPanel

    if ($featureContainer) { [void]$featureContainer.Children.Add($card) }
    [void]$script:FeatureList.Add(@{ Check = $cb; WinName = $WinName; Name = $Name })
}

$targetConfigBox = $featureContainer

$featHeader = New-Object System.Windows.Controls.TextBlock
$featHeader.Text = "Windows Optional Features"
$featHeader.FontSize = 18
$featHeader.FontWeight = "SemiBold"
$featHeader.Foreground = $accentBrush
$featHeader.Margin = [System.Windows.Thickness]::new(0, 5, 0, 15)
if ($targetConfigBox) { [void]$targetConfigBox.Children.Add($featHeader) }

Add-FeatureCard -Name "Hyper-V Platform" -WinName "Microsoft-Hyper-V-All" -Description "Hardware virtualization for VMs and Docker (Pro/Enterprise/Education; requires BIOS virtualization)" -RequiresPro $true
Add-FeatureCard -Name "WSL 2 (Linux)" -WinName "Microsoft-Windows-Subsystem-Linux,VirtualMachinePlatform" -Description "Windows Subsystem for Linux + Virtual Machine Platform (run 'wsl --update' after reboot)"
Add-FeatureCard -Name "Windows Sandbox" -WinName "Containers-DisposableClientVM" -Description "Isolated desktop environment for safe testing (Pro/Enterprise/Education)" -RequiresPro $true
Add-FeatureCard -Name ".NET Framework 3.5" -WinName "NetFx3" -Description "Required by legacy applications and games (requires Windows Update access)"

# Maintenance header
$maintHeader = New-Object System.Windows.Controls.TextBlock
$maintHeader.Text = "System Maintenance"
$maintHeader.FontSize = 18
$maintHeader.FontWeight = "SemiBold"
$maintHeader.Foreground = $dangerBrush
$maintHeader.Margin = [System.Windows.Thickness]::new(0, 25, 0, 10)
if ($targetConfigBox) { [void]$targetConfigBox.Children.Add($maintHeader) }

$maintDesc = New-Object System.Windows.Controls.TextBlock
$maintDesc.Text = "Deep System Clean runs Disk Cleanup for a safe allow-list of temp, cache, log, dump and superseded update categories (never touches Downloads, Recycle Bin, previous Windows installations or ESD recovery files)."
$maintDesc.Foreground = $textDimBrush
$maintDesc.FontSize = 13
$maintDesc.TextWrapping = "Wrap"
$maintDesc.Margin = [System.Windows.Thickness]::new(0, 0, 0, 5)
if ($targetConfigBox) { [void]$targetConfigBox.Children.Add($maintDesc) }

if ($btnInstallFeatures) { $btnInstallFeatures.Add_Click({
    # DISM can take minutes: run it in a separate process and stream the output instead of freezing the UI
    $names = @($script:FeatureList | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.WinName -split ',' } | Where-Object { $_ -match '^[A-Za-z0-9\-\.]+$' })
    if ($names.Count -eq 0) { [System.Windows.MessageBox]::Show("No features selected.", "Info", "OK", "Information"); return }
    $list = ($names | ForEach-Object { "'$_'" }) -join ', '
    $featureScript = @"
`$edition = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name EditionID -ErrorAction SilentlyContinue).EditionID
`$restart = `$false
`$failed = 0
foreach (`$f in @($list)) {
    if (`$edition -match 'Core' -and `$f -in @('Microsoft-Hyper-V-All', 'Containers-DisposableClientVM')) {
        Write-Output "  SKIPPED: `$f is not available on Windows `$edition (Home)."
        `$failed++
        continue
    }
    Write-Output "Enabling `$f ..."
    try {
        `$r = Enable-WindowsOptionalFeature -Online -FeatureName `$f -All -NoRestart -ErrorAction Stop
        if (`$r.RestartNeeded) { `$restart = `$true }
        Write-Output "  OK: `$f"
    } catch {
        `$failed++
        Write-Output "  FAILED: `$f - `$(`$_.Exception.Message)"
    }
}
if (`$restart) { Write-Output 'A RESTART is required to finish enabling the selected features.' }
if (`$failed -gt 0) { exit 1 }
if (`$restart) { exit 3010 }
exit 0
"@
    $btnInstallFeatures.IsEnabled = $false
    Write-AppLog "Enabling $($names.Count) Windows feature(s) in the background..." "ACTION"
    Start-PSStreamingCommand -PSScript $featureScript -OnComplete {
        param($result)
        if ($btnInstallFeatures) { $btnInstallFeatures.IsEnabled = $true }
        $code = @($result) | Select-Object -Last 1
        if ($code -eq 3010) {
            [System.Windows.MessageBox]::Show("Selected Windows features were enabled. A system restart is required to finish setup.", "Restart Required", "OK", "Information") | Out-Null
        } elseif ($code -ne 0) {
            [System.Windows.MessageBox]::Show("One or more Windows features failed to enable. Check the Activity Console for details.", "Feature Installation", "OK", "Warning") | Out-Null
        }
    }
}) }

if ($btnDeepClean) { $btnDeepClean.Add_Click({
    $result = [System.Windows.MessageBox]::Show("This will run Disk Cleanup in the background for a safe set of categories:`ntemporary files, caches, logs, crash dumps, Delivery Optimization files and superseded Windows Update files.`n`nNot touched: Downloads, Recycle Bin, previous Windows installations (rollback), Windows ESD files (Reset this PC) and language packs.`nNote: after Update Cleanup, already installed updates can no longer be uninstalled.`n`nContinue?", "Confirm Deep Clean", "YesNo", "Warning")
    if ($result -ne "Yes") { return }
    $btnDeepClean.IsEnabled = $false
    Write-AppLog "Starting Deep System Clean..." "ACTION"
    try {
        $regPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches"
        # Allow-list only: user data (Downloads, Recycle Bin) and recovery data (previous
        # installations, ESD files used by "Reset this PC", language packs) are never selected.
        # Use dedicated slot 0777 so admin/scheduled StateFlags0001 slots are never overwritten.
        $safeHandlers = @(
            "Active Setup Temp Folders", "BranchCache", "D3D Shader Cache", "Delivery Optimization Files",
            "Diagnostic Data Viewer database files", "Downloaded Program Files", "Feedback Hub Archive log files",
            "Internet Cache Files", "Old ChkDsk Files", "RetailDemo Offline Content", "Setup Log Files",
            "System error memory dump files", "System error minidump files", "Temporary Files",
            "Temporary Setup Files", "Thumbnail Cache", "Update Cleanup", "Upgrade Discarded Files",
            "Windows Error Reporting Files", "Windows Upgrade Log Files"
        )
        $enabled = 0
        Get-ChildItem $regPath | ForEach-Object {
            if ($safeHandlers -contains $_.PSChildName) {
                New-ItemProperty -Path $_.PSPath -Name "StateFlags0777" -Value 2 -PropertyType DWORD -Force | Out-Null
                $enabled++
            } else {
                Remove-ItemProperty -Path $_.PSPath -Name "StateFlags0777" -Force -ErrorAction SilentlyContinue
            }
        }
        Write-AppLog "Disk Cleanup categories selected: $enabled (safe allow-list, slot 777)." "INFO"
        Start-StreamingCommand -FileName "cleanmgr.exe" -ArgList @('/sagerun:777') -OnComplete {
            if ($btnDeepClean) { $btnDeepClean.IsEnabled = $true }
            Write-AppLog "Deep System Clean completed." "SUCCESS"
        }
    } catch {
        if ($btnDeepClean) { $btnDeepClean.IsEnabled = $true }
        Write-AppLog "Clean Error: $($_.Exception.Message)" "ERROR"
    }
}) }
# =============================================================================
# 11. DEBLOATER
# =============================================================================
# Use exact package names or publisher-qualified patterns to avoid matching unrelated third-party MSIX apps.
$bloatItems = [ordered]@{
    "News, Weather & Money"      = @(@("Microsoft.BingNews","Microsoft.BingWeather","Microsoft.BingFinance"), "Removes Bing News, Weather, and Money apps", $true)
    "Microsoft Solitaire"        = @(@("Microsoft.MicrosoftSolitaireCollection"), "Removes the pre-installed Solitaire game", $true)
    "Get Help & Tips"            = @(@("Microsoft.GetHelp","Microsoft.Getstarted"), "Removes Get Help and Tips (Warning: Win11 built-in troubleshooters rely on Get Help)", $false)
    "Feedback Hub"               = @(@("Microsoft.WindowsFeedbackHub"), "Removes the Feedback/Telemetry Hub", $true)
    "Cortana"                    = @(@("Microsoft.549981C3F5F10"), "Removes the standalone Cortana app (Win10 2004+ / Win11)", $true)
    "People App"                 = @(@("Microsoft.People"), "Removes People/Contacts integration", $false)
    "Media Player / Groove"      = @(@("Microsoft.ZuneMusic"), "Removes Media Player (Win11) / legacy Groove Music (Win10)", $false)
    "Movies & TV"                = @(@("Microsoft.ZuneVideo"), "Removes Movies and TV app", $false)
    "Disney+"                    = @(@("Disney.37853FC22B2CE"), "Removes pre-provisioned Disney+ Store app", $false)
    "3D Viewer & Paint 3D"       = @(@("Microsoft.Microsoft3DViewer","Microsoft.MSPaint"), "Removes 3D Viewer and Paint 3D", $false)
    "Office Hub"                 = @(@("Microsoft.MicrosoftOfficeHub"), "Removes My Office promotional app", $false)
    "OneNote"                    = @(@("Microsoft.Office.OneNote"), "Removes UWP OneNote app", $false)
    "Skype"                      = @(@("Microsoft.SkypeApp"), "Removes consumer Skype", $false)
    "Teams (Personal / Chat)"    = @(@("MicrosoftTeams"), "Removes legacy personal Win11 Chat (keeps work/school MSTeams)", $false)
    "Sticky Notes"               = @(@("Microsoft.MicrosoftStickyNotes"), "Removes Sticky Notes widget", $false)
    "Voice Recorder"             = @(@("Microsoft.WindowsSoundRecorder"), "Removes Voice Recorder", $false)
    "Calculator"                 = @(@("Microsoft.WindowsCalculator"), "Removes Calculator (caution!)", $false)
    "Windows Camera"             = @(@("Microsoft.WindowsCamera"), "Removes default Camera app", $false)
    "Alarms & Clock"             = @(@("Microsoft.WindowsAlarms"), "Removes Alarms and Timer app", $false)
    "Windows Maps"               = @(@("Microsoft.WindowsMaps"), "Removes offline Maps", $false)
    "To-Do"                      = @(@("Microsoft.Todos"), "Removes Microsoft To-Do", $false)
    "Mail, Calendar & Outlook"   = @(@("microsoft.windowscommunicationsapps","Microsoft.OutlookForWindows"), "Removes legacy Mail/Calendar and new Outlook for Windows", $false)
    "Xbox Game Bar"              = @(@("Microsoft.XboxGamingOverlay","Microsoft.XboxGameOverlay"), "Removes Win+G Game Bar (disable Game DVR too to avoid ms-gamingoverlay prompts)", $false)
    "Xbox App"                   = @(@("Microsoft.XboxApp","Microsoft.GamingApp"), "Removes legacy Xbox Companion and modern Xbox app", $false)
    "Xbox Identity Provider"     = @(@("Microsoft.XboxIdentityProvider"), "Caution: breaks sign-in for Game Pass, Minecraft, and Store games", $false)
    "Your Phone / Phone Link"    = @(@("Microsoft.YourPhone","Microsoft.PhoneLink"), "Removes Phone Link", $false)
    "Mixed Reality"              = @(@("Microsoft.MixedReality.Portal"), "Removes VR/MR Portal", $false)
    "Quick Assist"               = @(@("MicrosoftCorporationII.QuickAssist"), "Removes remote support tool", $false)
    "Wallet / Pay"               = @(@("Microsoft.Wallet"), "Removes Microsoft Pay/Wallet", $false)
}

foreach ($k in $bloatItems.Keys) {
    $data = $bloatItems[$k]
    $patterns = $data[0]; $desc = $data[1]; $defaultChecked = $data[2]

    $card = New-Object System.Windows.Controls.Border
    $card.CornerRadius = [System.Windows.CornerRadius]::new(8)
    $card.Background = $surfaceBrush
    $card.BorderBrush = $borderBrush
    $card.BorderThickness = [System.Windows.Thickness]::new(1)
    $card.Padding = [System.Windows.Thickness]::new(12, 10, 12, 10)
    $card.Margin = [System.Windows.Thickness]::new(4)
    $card.Width = 280
    $card.Cursor = [System.Windows.Input.Cursors]::Hand

    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.IsChecked = $defaultChecked
    $cb.Foreground = $textBrush
    $cb.FontSize = 13
    $cb.VerticalContentAlignment = "Top"

    $cbContent = New-Object System.Windows.Controls.StackPanel
    $nameText = New-Object System.Windows.Controls.TextBlock
    $nameText.Text = $k
    $nameText.FontWeight = "SemiBold"
    $descText = New-Object System.Windows.Controls.TextBlock
    $descText.Text = $desc
    $descText.Foreground = $textDimBrush
    $descText.FontSize = 11
    $descText.TextWrapping = "Wrap"
    $descText.Margin = [System.Windows.Thickness]::new(0, 3, 0, 0)
    [void]$cbContent.Children.Add($nameText)
    [void]$cbContent.Children.Add($descText)
    $cb.Content = $cbContent
    $card.Child = $cb

    $card.Add_MouseEnter({ $this.Background = $hoverBrush })
    $card.Add_MouseLeave({ $this.Background = $surfaceBrush })

    [void]$debloatContainer.Children.Add($card)
    [void]$script:DebloatList.Add(@{Check=$cb; Pat=$patterns; Name=$k; Recommended=[bool]$defaultChecked})
}

if ($btnDebloatSelectAll) { $btnDebloatSelectAll.Add_Click({ foreach ($i in $script:DebloatList) { $i.Check.IsChecked = $i.Recommended } }) }
if ($btnDebloatClear) { $btnDebloatClear.Add_Click({ foreach ($i in $script:DebloatList) { $i.Check.IsChecked = $false } }) }

if ($btnRemoveBloat) { $btnRemoveBloat.Add_Click({
    $selected = @($script:DebloatList | Where-Object { $_.Check.IsChecked -eq $true })
    if ($selected.Count -eq 0) {
        [System.Windows.MessageBox]::Show("No items selected.", "Info", "OK", "Information"); return
    }
    $result = [System.Windows.MessageBox]::Show(
        "Selected apps ($($selected.Count)) will be PERMANENTLY removed from your user profile.`nSome system apps cannot be easily restored without PowerShell or Microsoft Store.`n`nAre you sure?",
        "Confirm Debloat", "YesNo", "Warning")
    if ($result -ne [System.Windows.MessageBoxResult]::Yes) { return }

    Write-AppLog "Starting Debloat Process asynchronously..." "ACTION"
    $window.Cursor = [System.Windows.Input.Cursors]::Wait
    if ($btnRemoveBloat) { $btnRemoveBloat.IsEnabled = $false }

    $debloatData = @()
    foreach ($item in $selected) {
        $debloatData += @{ Name = $item.Name; Patterns = $item.Pat }
    }
    $chkProv = Get-UIElement "chkDebloatProvisioned"
    $alsoProvisioned = [bool]($chkProv -and $chkProv.IsChecked)

    Start-VdTask 'Invoke-VdDebloat' @{ Items = $debloatData; Provisioned = $alsoProvisioned; SH = (New-VdTaskContext) } -OnComplete {
        param($result)
        $totalRemoved = @($result) | Select-Object -Last 1
        $window.Cursor = [System.Windows.Input.Cursors]::Arrow
        if ($btnRemoveBloat) { $btnRemoveBloat.IsEnabled = $true }
        if ($null -eq $totalRemoved) {
            Write-AppLog "Debloat task did not return a count (check errors above)." "ERROR"
            return
        }
        Write-AppLog "Debloat sequence completed ($totalRemoved packages removed)!" "SUCCESS"
        [System.Windows.MessageBox]::Show("Cleanup operation complete! Total removed: $totalRemoved packages.", "Done", "OK", "Information")
    }
}) }
# =============================================================================
# 12. UPDATE & REPAIR CENTER
# =============================================================================
if ($btnUpdateApps) {
    $btnUpdateApps.Add_Click({
        if (-not (Test-WingetAvailable)) { return }
        $btnUpdateApps.IsEnabled = $false
        Write-AppLog "Starting: Update All Apps..." "ACTION"
        Start-StreamingCommand -FileName "winget" -ArgList @('upgrade', '--all', '--silent', '--include-unknown', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity') -OnComplete {
            if ($btnUpdateApps) { $btnUpdateApps.IsEnabled = $true }
        }
    })
}

# PSWindowsUpdate: pinned version, Authenticode-verified before import (runs in the child powershell.exe)
$script:PSWUBootstrap = @'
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
'@

if ($btnUpdateWindows) {
    $btnUpdateWindows.Add_Click({
        $res = [System.Windows.MessageBox]::Show("Search for and install available Windows Updates now?", "Windows Update", "YesNo", "Question")
        if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }
        $btnUpdateWindows.IsEnabled = $false
        Write-AppLog "Starting: Windows Update..." "ACTION"
        $wuScript = $script:PSWUBootstrap + "`r`nGet-WindowsUpdate -Install -AcceptAll -IgnoreReboot`r`nif (Get-WURebootStatus -Silent) { Write-Output 'A system restart is required to finish installing updates.'; exit 3010 }"
        Start-PSStreamingCommand -PSScript $wuScript -OnComplete {
            param($result)
            if ($btnUpdateWindows) { $btnUpdateWindows.IsEnabled = $true }
            $code = @($result) | Select-Object -Last 1
            if ($code -eq 3010) { [System.Windows.MessageBox]::Show("Windows Updates installed. A restart is required.", "Restart Required", "OK", "Information") | Out-Null }
        }
    })
}

if ($btnUpdateDrivers) {
    $btnUpdateDrivers.Add_Click({
        $res = [System.Windows.MessageBox]::Show("Search for and install available hardware driver updates via Windows Update?", "Driver Updates", "YesNo", "Question")
        if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }
        $btnUpdateDrivers.IsEnabled = $false
        Write-AppLog "Starting: Driver Updates..." "ACTION"
        $drvScript = $script:PSWUBootstrap + "`r`nGet-WindowsUpdate -UpdateType Driver -Install -AcceptAll -IgnoreReboot`r`nif (Get-WURebootStatus -Silent) { Write-Output 'A system restart is required to finish installing driver updates.'; exit 3010 }"
        Start-PSStreamingCommand -PSScript $drvScript -OnComplete {
            param($result)
            if ($btnUpdateDrivers) { $btnUpdateDrivers.IsEnabled = $true }
            $code = @($result) | Select-Object -Last 1
            if ($code -eq 3010) { [System.Windows.MessageBox]::Show("Driver updates installed. A restart is required.", "Restart Required", "OK", "Information") | Out-Null }
        }
    })
}

if ($btnUpdateStore) {
    $btnUpdateStore.Add_Click({
        if (-not (Test-WingetAvailable)) { return }
        $btnUpdateStore.IsEnabled = $false
        Write-AppLog "Starting: MS Store Updates..." "ACTION"
        Start-StreamingCommand -FileName "winget" -ArgList @('upgrade', '--all', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--source', 'msstore', '--include-unknown', '--disable-interactivity') -OnComplete {
            if ($btnUpdateStore) { $btnUpdateStore.IsEnabled = $true }
        }
    })
}

if ($btnRepairSfc) {
    $btnRepairSfc.Add_Click({
        $btnRepairSfc.IsEnabled = $false
        Write-AppLog "Starting: SFC Scan..." "ACTION"
        Start-StreamingCommand -FileName "sfc" -ArgList @('/scannow') -OnComplete {
            if ($btnRepairSfc) { $btnRepairSfc.IsEnabled = $true }
        }
    })
}

if ($btnRepairDism) {
    $btnRepairDism.Add_Click({
        $btnRepairDism.IsEnabled = $false
        Write-AppLog "Starting: DISM Repair..." "ACTION"
        Start-StreamingCommand -FileName "dism" -ArgList @('/Online', '/Cleanup-Image', '/RestoreHealth') -OnComplete {
            if ($btnRepairDism) { $btnRepairDism.IsEnabled = $true }
        }
    })
}

if ($btnResetNetwork) {
    $btnResetNetwork.Add_Click({
        $res = [System.Windows.MessageBox]::Show("This will flush DNS, reset Winsock and reset the TCP/IP stack (static IP/DNS settings may be cleared and a reboot is recommended).`nContinue?", "Reset Network Stack", "YesNo", "Warning")
        if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }
        $btnResetNetwork.IsEnabled = $false
        Write-AppLog "Starting: Network Reset..." "ACTION"
        $netScript = @'
$failed = 0
ipconfig /flushdns; if ($LASTEXITCODE -ne 0) { $failed++ }
netsh winsock reset; if ($LASTEXITCODE -ne 0) { $failed++ }
netsh int ip reset; if ($LASTEXITCODE -ne 0) { $failed++ }
if ($failed -gt 0) { Write-Host "Network reset finished with $failed error(s)."; exit 1 }
Write-Host "Network stack reset complete. Please reboot."
exit 0
'@
        Start-PSStreamingCommand -PSScript $netScript -OnComplete {
            if ($btnResetNetwork) { $btnResetNetwork.IsEnabled = $true }
        }
    })
}

if ($btnFixUpdates) {
    $btnFixUpdates.Add_Click({
        $result = [System.Windows.MessageBox]::Show("This will stop Windows Update services, archive SoftwareDistribution and catroot2 to timestamped .bak folders, and restart the services.`nContinue?", "Emergency Fix", "YesNo", "Warning")
        if ($result -ne [System.Windows.MessageBoxResult]::Yes) { return }
        $btnFixUpdates.IsEnabled = $false
        Write-AppLog "Starting: Emergency WU Fix..." "WARN"
        $fixScript = @'
$ErrorActionPreference = 'Stop'
$svcs = @('wuauserv', 'cryptSvc', 'bits', 'msiserver', 'UsoSvc', 'DoSvc')
$wasRunning = @()
$failed = 0
try {
    foreach ($s in $svcs) {
        $obj = Get-Service -Name $s -ErrorAction SilentlyContinue
        if ($obj -and $obj.Status -eq 'Running') {
            $wasRunning += $s
            try { Stop-Service -Name $s -Force -ErrorAction Stop } catch { Write-Host "Warning stopping ${s}: $($_.Exception.Message)" }
        }
    }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    foreach ($dir in @((Join-Path $env:SystemRoot 'SoftwareDistribution'), (Join-Path $env:SystemRoot 'System32\catroot2'))) {
        if (Test-Path -LiteralPath $dir) {
            $bak = "${dir}.bak_${stamp}"
            try {
                Rename-Item -LiteralPath $dir -NewName (Split-Path $bak -Leaf) -ErrorAction Stop
                Write-Host "Archived $dir -> $bak"
            } catch {
                $failed++
                Write-Host "FAILED to archive ${dir}: $($_.Exception.Message)"
            }
        }
    }
} finally {
    foreach ($s in $wasRunning) {
        try { Start-Service -Name $s -ErrorAction Stop } catch { Write-Host "Warning restarting ${s}: $($_.Exception.Message)" }
    }
}
if ($failed -gt 0) { Write-Host "WU reset finished with $failed error(s)."; exit 1 }
Write-Host "WU components successfully reset."
exit 0
'@
        Start-PSStreamingCommand -PSScript $fixScript -OnComplete {
            if ($btnFixUpdates) { $btnFixUpdates.IsEnabled = $true }
        }
    })
}
# =============================================================================
# 13. BACKUP & RESTORE CENTER
# =============================================================================

# Export .vdowns System Profile
if ($btnExportProfile) {
    $btnExportProfile.Add_Click({
        $sfd = New-Object System.Windows.Forms.SaveFileDialog
        $sfd.Filter = "VDOWNS Profile (*.vdowns)|*.vdowns|JSON Files (*.json)|*.json"
        $sfd.FileName = "VDOWNS_Profile_$(Get-Date -Format 'yyyyMMdd').vdowns"
        if ($sfd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            try {
                $profileObj = @{
                    Version         = $script:VdownsVersion
                    Date            = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
                    SelectedApps    = @($script:InstallList | Where-Object { $_.Check.IsChecked } | ForEach-Object { @{ Id = $_.Id; Name = $_.Name } })
                    SelectedTweaks  = @($script:TweakList | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.Name })
                    SelectedDebloat = @($script:DebloatList | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.Name })
                }
                $jsonStr = $profileObj | ConvertTo-Json -Depth 5
                Set-Content -Path $sfd.FileName -Value $jsonStr -Encoding UTF8 -ErrorAction Stop
                Write-AppLog "Profile exported to: $($sfd.FileName)" "SUCCESS"
                [System.Windows.MessageBox]::Show("Profile saved successfully!`nPath: $($sfd.FileName)", "Profile Saved", "OK", "Information")
            } catch {
                Write-AppLog "Failed to export profile: $($_.Exception.Message)" "ERROR"
            }
        }
    })
}

# Import .vdowns System Profile
if ($btnImportProfile) {
    $btnImportProfile.Add_Click({
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Filter = "VDOWNS Profile (*.vdowns)|*.vdowns|JSON Files (*.json)|*.json"
        if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            try {
                $rawJson = Get-Content -LiteralPath $ofd.FileName -Raw -Encoding UTF8 | ConvertFrom-Json
                $props = @($rawJson.PSObject.Properties.Name)
                if (($props -notcontains 'SelectedApps') -and ($props -notcontains 'SelectedTweaks') -and ($props -notcontains 'SelectedDebloat')) {
                    throw "File is not a valid VDOWNS profile (missing SelectedApps/SelectedTweaks/SelectedDebloat)."
                }

                # Reset current selections before applying profile
                foreach ($item in $script:InstallList) { $item.Check.IsChecked = $false }
                foreach ($t in $script:TweakList)      { $t.Check.IsChecked = $false }
                foreach ($d in $script:DebloatList)    { $d.Check.IsChecked = $false }

                # Check matching apps (support both raw ID list and object list)
                $importedApps = @()
                if ($null -ne $rawJson.SelectedApps) {
                    $importedApps = @($rawJson.SelectedApps | Where-Object { $_ } | ForEach-Object { if ($_.Id) { "$($_.Id)" } else { "$_" } })
                }
                $appCount = 0
                foreach ($item in $script:InstallList) {
                    if ($importedApps -contains $item.Id) {
                        $item.Check.IsChecked = $true
                        $appCount++
                    }
                }
                Update-AppSelectionState

                $importedTweaks = if ($null -ne $rawJson.SelectedTweaks) { @($rawJson.SelectedTweaks | Where-Object { $_ }) } else { @() }
                $tweakCount = 0
                foreach ($t in $script:TweakList) {
                    if ($importedTweaks -contains $t.Name) { $t.Check.IsChecked = $true; $tweakCount++ }
                }

                $importedDebloat = if ($null -ne $rawJson.SelectedDebloat) { @($rawJson.SelectedDebloat | Where-Object { $_ }) } else { @() }
                $debloatCount = 0
                foreach ($d in $script:DebloatList) {
                    if ($importedDebloat -contains $d.Name) { $d.Check.IsChecked = $true; $debloatCount++ }
                }

                $missingApps = @($importedApps | Where-Object { $id = $_; ($script:InstallList | Where-Object { $_.Id -eq $id }).Count -eq 0 }).Count
                $missNote = if ($missingApps -gt 0) { "`n($missingApps app ID(s) from the profile were not found in the current catalog.)" } else { "" }
                Write-AppLog "Profile imported from: $($ofd.FileName) ($appCount apps, $tweakCount tweaks, $debloatCount debloat)" "SUCCESS"
                Show-Page "install"
                [System.Windows.MessageBox]::Show("Profile imported successfully!`nApps: $appCount | Tweaks: $tweakCount | Debloat: $debloatCount$missNote`nClick INSTALL SELECTED to begin installation.", "Profile Loaded", "OK", "Information")
            } catch {
                Write-AppLog "Failed to import profile: $($_.Exception.Message)" "ERROR"
                [System.Windows.MessageBox]::Show("Could not import profile:`n$($_.Exception.Message)", "Import Error", "OK", "Error")
            }
        }
    })
}

# Generate Unattended Standalone Setup Script (.ps1)
if ($btnExportUnattendedScript) {
    $btnExportUnattendedScript.Add_Click({
        $sfd = New-Object System.Windows.Forms.SaveFileDialog
        $sfd.Filter = "PowerShell Script (*.ps1)|*.ps1"
        $sfd.FileName = "VDOWNS_Unattended_Setup_$(Get-Date -Format 'yyyyMMdd').ps1"
        if ($sfd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            try {
                $selectedApps = @($script:InstallList | Where-Object { $_.Check.IsChecked } | ForEach-Object { $_.Id })
                $selectedTweakItems = @($script:TweakList | Where-Object { $_.Check.IsChecked })
                $selectedDebloatItems = @($script:DebloatList | Where-Object { $_.Check.IsChecked })

                # Single-quoted literals in the generated script: nothing in the data gets expanded there
                $appsLines = ($selectedApps | ForEach-Object { "    '" + ($_ -replace "'", "''") + "'" }) -join "`r`n"
                $debloatPatterns = @($selectedDebloatItems | ForEach-Object { $_.Pat } | ForEach-Object { $_ })
                $debloatLines = ($debloatPatterns | ForEach-Object { "    '" + ($_ -replace "'", "''") + "'" }) -join "`r`n"

                # Embed the exact Do block the GUI runs for every selected tweak (plus parent registry key creation)
                $tweakBlocks = foreach ($t in $selectedTweakItems) {
                    $tn = $t.Name -replace "'", "''"
                    $body = $t.Do.ToString().Trim()
                    $regPaths = @($t.State | Where-Object { $_ -and $_.Reg } | ForEach-Object { $_.Reg } | Sort-Object -Unique)
                    $prepLines = ($regPaths | ForEach-Object {
                        $rp = $_ -replace "'", "''"
                        "        if (-not (Test-Path -LiteralPath '$rp')) { New-Item -Path '$rp' -Force | Out-Null }"
                    }) -join "`r`n"
                    $prepBlock = if ($prepLines) { "$prepLines`r`n" } else { "" }
@"
try {
    Write-Host 'Applying: $tn' -ForegroundColor Cyan
    & {
        `$ErrorActionPreference = 'Stop'
$prepBlock        $body
    }
    `$tweaksApplied++
} catch {
    Write-Host ('Failed: $tn - ' + `$_.Exception.Message) -ForegroundColor Red
}
"@
                }
                $tweaksBlock = if ($tweakBlocks) { ($tweakBlocks -join "`r`n") } else { "Write-Host 'No tweaks selected.' -ForegroundColor DarkGray" }

                $scriptContent = @"
<#
.SYNOPSIS
    VDOWNS PRIME v$($script:VdownsVersion) - Automated Standalone Unattended Deployment Script
    Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
#>
# Self-elevation check
if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")) {
    Start-Process powershell.exe "-NoProfile -ExecutionPolicy Bypass -File `"`$PSCommandPath`"" -Verb RunAs
    Exit
}

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "   VDOWNS PRIME - Standalone Unattended Deployment Engine  " -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

# 1. Restore Point
try {
    Write-Host "`n[1/4] Creating System Restore Point..." -ForegroundColor Yellow
    `$sysDrive = if (`$env:SystemDrive) { "`$(`$env:SystemDrive)\" } else { "C:\" }
    Enable-ComputerRestore -Drive `$sysDrive -ErrorAction Stop
    Checkpoint-Computer -Description "VDOWNS_Automated_Setup" -RestorePointType "MODIFY_SETTINGS" -ErrorAction Stop
    Write-Host "Restore point created." -ForegroundColor Green
} catch {
    Write-Host "Restore point skipped: `$(`$_.Exception.Message)" -ForegroundColor DarkGray
}

# 2. Batch Winget Installations
Write-Host "`n[2/4] Installing Applications via Winget..." -ForegroundColor Yellow
`$appsToInstall = @(
$appsLines
)
if (`$appsToInstall.Count -gt 0 -and -not (Get-Command winget -ErrorAction SilentlyContinue)) {
    Write-Host "Winget not found - skipping application installs." -ForegroundColor Red
} else {
    foreach (`$appId in `$appsToInstall) {
        if ([string]::IsNullOrWhiteSpace(`$appId)) { continue }
        Write-Host "Installing `$appId..." -ForegroundColor Cyan
        winget install --id `$appId -e --silent --accept-source-agreements --accept-package-agreements --disable-interactivity
        if (`$LASTEXITCODE -ne 0 -and `$LASTEXITCODE -notin @(-1978335135, -1978335189, 3010, 1641)) {
            Write-Host "  Failed (`$LASTEXITCODE): `$appId" -ForegroundColor Red
        }
    }
}

# 3. System Tweaks Execution
Write-Host "`n[3/4] Applying System Tweaks..." -ForegroundColor Yellow
`$tweaksApplied = 0
$tweaksBlock

# 4. Debloater Execution
Write-Host "`n[4/4] Removing Selected Bloatware Packages..." -ForegroundColor Yellow
`$debloatPatterns = @(
$debloatLines
)
foreach (`$pattern in `$debloatPatterns) {
    `$found = @(Get-AppxPackage -AllUsers -Name `$pattern -EA SilentlyContinue | Where-Object { -not `$_.NonRemovable -and -not `$_.IsFramework })
    foreach (`$pkg in `$found) {
        Write-Host "Removing: `$(`$pkg.Name)" -ForegroundColor Cyan
        try { Remove-AppxPackage -Package `$pkg.PackageFullName -AllUsers -ErrorAction Stop }
        catch { Write-Host "Could not remove `$(`$pkg.Name): `$(`$_.Exception.Message)" -ForegroundColor Red }
    }
}

# Explorer Refresh
if (`$tweaksApplied -gt 0) { Stop-Process -Name explorer -Force -EA SilentlyContinue }
Write-Host "`n==========================================================" -ForegroundColor Green
Write-Host "DEPLOYMENT COMPLETE!" -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Green
"@
                Set-Content -Path $sfd.FileName -Value $scriptContent -Encoding UTF8
                Write-AppLog "Unattended setup script generated: $($sfd.FileName)" "SUCCESS"
                [System.Windows.MessageBox]::Show("Standalone setup script generated successfully!`nPath: $($sfd.FileName)", "Script Generated", "OK", "Information")
            } catch {
                Write-AppLog "Failed to generate script: $($_.Exception.Message)" "ERROR"
            }
        }
    })
}

# Backup AppData Configurations (.zip) (Asynchronous Runspace)
if ($btnBackupConfig) {
    $btnBackupConfig.Add_Click({
        $sfd = New-Object System.Windows.Forms.SaveFileDialog
        $sfd.Filter = "Zip Files (*.zip)|*.zip"
        $sfd.FileName = "VDOWNS_ConfigBackup_$(Get-Date -Format 'yyyyMMdd').zip"
        if ($sfd.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $destZip = $sfd.FileName

        Write-AppLog "Starting AppData Configuration Backup in background..." "ACTION"
        $btnBackupConfig.IsEnabled = $false

        Start-VdTask 'Invoke-VdConfigBackup' @{ DestZip = $destZip; SH = (New-VdTaskContext) } -OnComplete { if ($btnBackupConfig) { $btnBackupConfig.IsEnabled = $true } }
    })
}

# Restore AppData Configurations (.zip) (Asynchronous Runspace)
if ($btnRestoreConfig) {
    $btnRestoreConfig.Add_Click({
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Filter = "Zip Files (*.zip)|*.zip"
        if ($ofd.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
        $srcZip = $ofd.FileName

        # Show what the archive will overwrite before touching anything
        $knownItems = [ordered]@{
            "VSCode_User"                      = "VS Code settings"
            "Cursor_User"                      = "Cursor settings"
            ".gitconfig"                       = "Git config"
            "Microsoft.PowerShell_profile.ps1" = "Windows PowerShell profile (runs code every time PowerShell starts)"
            "PowerShell7_profile.ps1"          = "PowerShell 7 profile (runs code every time PowerShell starts)"
            "Terminal_settings.json"           = "Windows Terminal settings"
            "NotepadPlusPlus"                  = "Notepad++ settings"
            "SSH_Config"                       = "SSH config"
            "vscode_extensions.txt"            = "VS Code extension list (extensions will be installed from the Marketplace)"
        }
        $zipPeek = $null
        try {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zipPeek = [System.IO.Compression.ZipFile]::OpenRead($srcZip)
            $topNames = @($zipPeek.Entries | ForEach-Object { ($_.FullName -replace '\\', '/').Split('/')[0] } | Sort-Object -Unique)
        } catch {
            Write-AppLog "Cannot read backup archive: $($_.Exception.Message)" "ERROR"
            return
        } finally {
            if ($zipPeek) { $zipPeek.Dispose() }
        }
        $found = @($knownItems.Keys | Where-Object { $topNames -contains $_ } | ForEach-Object { " - " + $knownItems[$_] })
        if ($found.Count -eq 0) {
            [System.Windows.MessageBox]::Show("This file does not look like a VDOWNS configuration backup.", "Restore", "OK", "Warning")
            return
        }
        $confirmMsg = "The following will be overwritten:`n" + ($found -join "`n") + "`n`nOnly restore backups you created yourself: profiles and extensions can run code.`nYour current files are first saved to %LOCALAPPDATA%\VDOWNS\PreRestore_<date>.`n`nContinue?"
        $res = [System.Windows.MessageBox]::Show($confirmMsg, "Confirm Restore", "YesNo", "Warning")
        if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }

        Write-AppLog "Restoring AppData Configuration Backup in background..." "WARN"
        $btnRestoreConfig.IsEnabled = $false

        Start-VdTask 'Invoke-VdConfigRestore' @{ SrcZip = $srcZip; SH = (New-VdTaskContext) } -OnComplete { if ($btnRestoreConfig) { $btnRestoreConfig.IsEnabled = $true } }
    })
}

# Winget Native Export
if ($btnWingetExport) {
    $btnWingetExport.Add_Click({
        if (-not (Test-WingetAvailable)) { return }
        $sfd = New-Object System.Windows.Forms.SaveFileDialog
        $sfd.Filter = "JSON Files (*.json)|*.json"
        $sfd.FileName = "Winget_Installed_$(Get-Date -Format 'yyyyMMdd').json"
        if ($sfd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $btnWingetExport.IsEnabled = $false
            Write-AppLog "Exporting Winget package list..." "ACTION"
            Start-StreamingCommand -FileName "winget" -ArgList @('export', '-o', $sfd.FileName, '--accept-source-agreements', '--disable-interactivity') -OnComplete {
                if ($btnWingetExport) { $btnWingetExport.IsEnabled = $true }
            }
        }
    })
}

# Winget Native Import
if ($btnWingetImport) {
    $btnWingetImport.Add_Click({
        if (-not (Test-WingetAvailable)) { return }
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Filter = "JSON Files (*.json)|*.json"
        if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $confirm = [System.Windows.MessageBox]::Show("Import and install all packages listed in:`n$($ofd.FileName)`n`nOnly import manifests you trust. Continue?", "Confirm Winget Import", "YesNo", "Warning")
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            $btnWingetImport.IsEnabled = $false
            Write-AppLog "Importing Winget package list..." "ACTION"
            Start-StreamingCommand -FileName "winget" -ArgList @('import', '-i', $ofd.FileName, '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity') -OnComplete {
                if ($btnWingetImport) { $btnWingetImport.IsEnabled = $true }
            }
        }
    })
}
# =============================================================================
# 13B. PC HEALTH SCORE & 1-CLICK PRIME OPTIMIZATION
# =============================================================================
function Get-SystemHealthScore {
    $score = 100
    $deductions = [System.Collections.ArrayList]::new()

    # 1. Telemetry DiagTrack service
    try {
        $svc = Get-Service -Name "DiagTrack" -ErrorAction SilentlyContinue
        if ($svc -and $svc.Status -eq "Running") {
            $score -= 15
            [void]$deductions.Add("Telemetry service active (-15)")
        }
    } catch { Write-Verbose "Health check skipped: $($_.Exception.Message)" }

    # 2. AllowTelemetry registry
    try {
        $val = (Get-ItemProperty -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection" -Name "AllowTelemetry" -EA SilentlyContinue).AllowTelemetry
        if ($val -ne 0) {
            $score -= 15
            [void]$deductions.Add("Telemetry policies enabled (-15)")
        }
    } catch { Write-Verbose "Health check skipped: $($_.Exception.Message)" }

    # 3. GameDVR
    try {
        $g = (Get-ItemProperty -Path "HKCU:\System\GameConfigStore" -Name "GameDVR_Enabled" -EA SilentlyContinue).GameDVR_Enabled
        $cap = (Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR" -Name "AppCaptureEnabled" -EA SilentlyContinue).AppCaptureEnabled
        if ($g -eq 1 -or $cap -eq 1) {
            $score -= 10
            [void]$deductions.Add("Xbox GameDVR background recorder active (-10)")
        }
    } catch { Write-Verbose "Health check skipped: $($_.Exception.Message)" }

    # 4. SysMain
    try {
        $sm = Get-Service -Name "SysMain" -ErrorAction SilentlyContinue
        if ($sm -and $sm.Status -eq "Running") {
            $score -= 10
            [void]$deductions.Add("SysMain Superfetch active (-10)")
        }
    } catch { Write-Verbose "Health check skipped: $($_.Exception.Message)" }

    # 5. Restore Point Check (Instant Registry Lookup)
    try {
        $rpReg = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore"
        $rpDisabled = (Get-ItemProperty -Path $rpReg -Name "RPSessionInterval" -ErrorAction SilentlyContinue).RPSessionInterval
        $lastSeq = (Get-ItemProperty -Path $rpReg -Name "LastSequenceNumber" -ErrorAction SilentlyContinue).LastSequenceNumber
        if ($rpDisabled -eq 0 -or $null -eq $lastSeq -or $lastSeq -le 0) {
            $score -= 10
            [void]$deductions.Add("System Protection disabled or no restore point recorded (-10)")
        }
    } catch { Write-Verbose "Health check skipped: $($_.Exception.Message)" }

    # 6. File extensions hidden
    try {
        $he = (Get-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name "HideFileExt" -EA SilentlyContinue).HideFileExt
        if ($he -ne 0) {
            $score -= 10
            [void]$deductions.Add("Known file extensions hidden (-10)")
        }
    } catch { Write-Verbose "Health check skipped: $($_.Exception.Message)" }

    $finalScore = [math]::Max(0, [math]::Min(100, $score))
    return @{ Score = $finalScore; Deductions = $deductions }
}

function Update-HealthScoreUI {
    $res = Get-SystemHealthScore
    if ($lblHealthScore) {
        $lblHealthScore.Text = "$($res.Score)/100"
        $lblHealthScore.ToolTip = if ($res.Deductions.Count -gt 0) {
            "Deductions:`n - " + ($res.Deductions -join "`n - ")
        } else {
            "All 6 baseline checks passed."
        }
        if ($res.Score -ge 80) {
            $lblHealthScore.Foreground = (Get-VdBrush "#3FB950")
        } elseif ($res.Score -ge 50) {
            $lblHealthScore.Foreground = (Get-VdBrush "#D29922")
        } else {
            $lblHealthScore.Foreground = (Get-VdBrush "#F85149")
        }
    }
}

if ($btnRefreshHealth) {
    $btnRefreshHealth.Add_Click({
        Update-HealthScoreUI
        Write-AppLog "System optimization health score refreshed." "INFO"
    })
}

if ($btnPrimeBoost) {
    $btnPrimeBoost.Add_Click({
        $msg = "⚡ PRIME 1-CLICK SYSTEM OPTIMIZATION`n`nThis action will safely apply recommended system baselines (with Revert snapshots):`n1. Create a System Restore Point ('VDOWNS_PrimeBoost')`n2. Disable Windows Telemetry & DiagTrack background data collection`n3. Disable Xbox Game DVR background recording`n4. Disable SysMain Superfetch`n5. Enable file extensions and Dark Mode`n6. Safely purge temporary Windows cache`n`nDo you want to proceed?"
        $res = [System.Windows.MessageBox]::Show($msg, "Confirm Prime Optimization", "YesNo", "Question")
        if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }

        Write-AppLog "Executing 1-Click Prime Optimization pipeline..." "ACTION"
        $btnPrimeBoost.IsEnabled = $false
        if ($btnApplyTweaks) { $btnApplyTweaks.IsEnabled = $false }
        if ($btnRevertTweaks) { $btnRevertTweaks.IsEnabled = $false }

        Start-VdTask 'Invoke-VdPrimeBoost' @{ SH = (New-VdTaskContext) } -OnComplete {
            if ($btnPrimeBoost) { $btnPrimeBoost.IsEnabled = $true }
            if ($btnApplyTweaks) { $btnApplyTweaks.IsEnabled = $true }
            if ($btnRevertTweaks) { $btnRevertTweaks.IsEnabled = $true }
            Update-TweakSnapshotBadge
            Update-HealthScoreUI
            Write-AppLog "Health score refreshed after Prime Optimization." "INFO"
        }
    })
}
# =============================================================================
# 13C. DNS OPTIMIZER & LATENCY BENCHMARK
# =============================================================================
function Get-ActivePhysicalAdapter {
    $excludePattern = "Virtual|Hyper-V|Loopback|WSL|VPN|TAP|PANGP|WireGuard|Tailscale|ZeroTier|Wintun|CloudflareWARP|NordLynx|VMware|VMnet|AnyConnect|Hamachi|Bluetooth"
    $phys = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" -and $_.InterfaceDescription -notmatch $excludePattern })
    if ($phys.Count -gt 0) { return $phys }
    # Fallback for VMs whose sole primary NIC is virtual
    @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Up" -and $_.InterfaceDescription -notmatch $excludePattern })
}

function Update-ActiveDnsAdapterLabel {
    try {
        $actAdapters = Get-ActivePhysicalAdapter
        if ($lblActiveDnsAdapter) {
            $lblActiveDnsAdapter.Text = if ($actAdapters.Count -gt 0) { "Active: " + (($actAdapters | ForEach-Object { $_.Name }) -join ", ") } else { "Active: None detected" }
        }
    } catch { Write-Verbose "Active adapter label not updated: $($_.Exception.Message)" }
}

# IPv4 and IPv6 are kept separate so IPv6-disabled adapters still apply IPv4 DNS cleanly
$script:DnsProviders = [ordered]@{
    "Cloudflare (1.1.1.1 / 1.0.0.1) - Privacy & Low Latency"        = @{ V4 = @("1.1.1.1", "1.0.0.1");           V6 = @("2606:4700:4700::1111", "2606:4700:4700::1001") }
    "Google Public DNS (8.8.8.8 / 8.8.4.4) - Fast & Reliable"        = @{ V4 = @("8.8.8.8", "8.8.4.4");           V6 = @("2001:4860:4860::8888", "2001:4860:4860::8844") }
    "AdGuard DNS (94.140.14.14 / 94.140.15.15) - Ad & Tracker Block" = @{ V4 = @("94.140.14.14", "94.140.15.15"); V6 = @("2a10:50c0::ad1:ff", "2a10:50c0::ad2:ff") }
    "Quad9 (9.9.9.9 / 149.112.112.112) - Malware Threat Protection"  = @{ V4 = @("9.9.9.9", "149.112.112.112");   V6 = @("2620:fe::fe", "2620:fe::9") }
}

if ($cbDnsProvider) {
    $cbDnsProvider.Items.Clear()
    foreach ($k in $script:DnsProviders.Keys) { [void]$cbDnsProvider.Items.Add($k) }
    $cbDnsProvider.SelectedIndex = 0
}

Update-ActiveDnsAdapterLabel

if ($btnApplyDns) {
    $btnApplyDns.Add_Click({
        $adapters = Get-ActivePhysicalAdapter
        Update-ActiveDnsAdapterLabel
        if ($adapters.Count -eq 0) {
            Write-AppLog "No active physical network adapter detected." "ERROR"
            [System.Windows.MessageBox]::Show("No active physical network adapter detected.", "DNS", "OK", "Warning") | Out-Null
            return
        }
        $selectedKey = $cbDnsProvider.SelectedItem
        $provider = $script:DnsProviders[$selectedKey]
        if (-not $provider) { return }
        $ok = @(); $failed = @(); $appliedList = @()
        foreach ($a in $adapters) {
            $ipv6On = $false
            try {
                $b6 = Get-NetAdapterBinding -Name $a.Name -ComponentID 'ms_tcpip6' -ErrorAction SilentlyContinue
                $ipv6On = [bool]($b6 -and $b6.Enabled)
            } catch { $ipv6On = $false }

            $servers = if ($ipv6On) { @($provider.V4) + @($provider.V6) } else { @($provider.V4) }
            try {
                Set-DnsClientServerAddress -InterfaceIndex $a.InterfaceIndex -ServerAddresses $servers -ErrorAction Stop
                $ok += "$($a.Name)$(if ($ipv6On) { ' (IPv4+IPv6)' } else { ' (IPv4)' })"
                $appliedList = $servers
            } catch {
                # Fallback to IPv4-only if dual-stack call fails on an adapter
                if ($ipv6On) {
                    try {
                        Set-DnsClientServerAddress -InterfaceIndex $a.InterfaceIndex -ServerAddresses $provider.V4 -ErrorAction Stop
                        $ok += "$($a.Name) (IPv4 only)"
                        $appliedList = $provider.V4
                        Write-AppLog "IPv6 DNS skipped on '$($a.Name)'; applied IPv4 only." "WARN"
                    } catch {
                        $failed += "$($a.Name): $($_.Exception.Message)"
                    }
                } else {
                    $failed += "$($a.Name): $($_.Exception.Message)"
                }
            }
        }
        try { Clear-DnsClientCache -ErrorAction Stop } catch { Write-AppLog "Could not flush the DNS cache: $($_.Exception.Message)" "WARN" }
        if ($ok.Count -gt 0) { Write-AppLog "DNS set to $selectedKey on: $($ok -join ', ')." "SUCCESS" }
        foreach ($f in $failed) { Write-AppLog "DNS change failed on $f" "ERROR" }
        $shownServers = if ($appliedList.Count -gt 0) { $appliedList } else { $provider.V4 }
        $summary = if ($failed.Count -eq 0) { "DNS updated on: $($ok -join ', ')" } else { "Updated: $($ok -join ', ')`nFailed: $($failed.Count) adapter(s) - see the log." }
        [System.Windows.MessageBox]::Show("$summary`n`nServers:`n$($shownServers -join "`n")", "DNS", "OK", $(if ($failed.Count -eq 0) { "Information" } else { "Warning" })) | Out-Null
    })
}

if ($btnResetDns) {
    $btnResetDns.Add_Click({
        $adapters = Get-ActivePhysicalAdapter
        Update-ActiveDnsAdapterLabel
        if ($adapters.Count -eq 0) {
            Write-AppLog "No active physical network adapter detected." "ERROR"
            [System.Windows.MessageBox]::Show("No active physical network adapter detected.", "DNS Reset", "OK", "Warning") | Out-Null
            return
        }
        $ok = @(); $failed = @()
        foreach ($a in $adapters) {
            try {
                Set-DnsClientServerAddress -InterfaceIndex $a.InterfaceIndex -ResetServerAddresses -ErrorAction Stop
                $ok += $a.Name
                Write-AppLog "DNS on '$($a.Name)' reset to automatic (DHCP)." "SUCCESS"
            } catch {
                $failed += "$($a.Name): $($_.Exception.Message)"
                Write-AppLog "DNS reset failed on '$($a.Name)': $($_.Exception.Message)" "ERROR"
            }
        }
        try { Clear-DnsClientCache -ErrorAction Stop } catch { Write-AppLog "Could not flush the DNS cache: $($_.Exception.Message)" "WARN" }
        $summary = if ($failed.Count -eq 0) { "DNS reset to automatic (DHCP) on: $($ok -join ', ')" } else { "Reset: $($ok -join ', ')`nFailed: $($failed.Count) adapter(s) - see the log." }
        [System.Windows.MessageBox]::Show($summary, "DNS Reset", "OK", $(if ($failed.Count -eq 0) { "Information" } else { "Warning" })) | Out-Null
    })
}

if ($btnPingDns) {
    $btnPingDns.Add_Click({
        $btnPingDns.IsEnabled = $false
        Write-AppLog "Starting DNS lookup benchmark in the background..." "ACTION"
        Start-PSStreamingCommand -PSScript @'
# Pre-load DnsClient and run a throwaway warm-up so the first resolver does not pay module autoload latency.
Import-Module DnsClient -ErrorAction SilentlyContinue
$targets = [ordered]@{ 'Cloudflare' = '1.1.1.1'; 'Google' = '8.8.8.8'; 'Quad9' = '9.9.9.9'; 'AdGuard' = '94.140.14.14' }
$names = @('example.com', 'microsoft.com', 'wikipedia.org', 'github.com')
try { $null = Resolve-DnsName -Name 'example.com' -Server '1.1.1.1' -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop } catch { Write-Verbose "Warm-up lookup skipped." }

# Interleave queries across resolvers to reduce burst/cache bias.
$samples = @{}
foreach ($k in $targets.Keys) { $samples[$k] = [System.Collections.ArrayList]::new() }

foreach ($n in $names) {
    foreach ($k in $targets.Keys) {
        $ip = $targets[$k]
        try {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $null = Resolve-DnsName -Name $n -Server $ip -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop
            $sw.Stop()
            [void]$samples[$k].Add($sw.Elapsed.TotalMilliseconds)
        } catch { Write-Verbose "Lookup of $n via $ip failed: $($_.Exception.Message)" }
    }
}

$rows = foreach ($k in $targets.Keys) {
    $ip = $targets[$k]
    $times = @($samples[$k] | Sort-Object)
    if ($times.Count -gt 0) {
        $mid = [int][math]::Floor($times.Count / 2)
        $median = if (($times.Count % 2) -eq 1) { $times[$mid] } else { ($times[$mid - 1] + $times[$mid]) / 2.0 }
        $medRounded = [math]::Round($median, 1)
        Write-Host ("{0,-11} {1,-15} {2,7} ms median  ({3}/{4} lookups ok)" -f $k, $ip, $medRounded, $times.Count, $names.Count)
        [pscustomobject]@{ Name = $k; Median = $medRounded; Ok = $times.Count }
    } else {
        Write-Host ("{0,-11} {1,-15}  no response" -f $k, $ip)
    }
}

# Prefer resolvers with the highest success count first, then lowest median latency.
$best = $rows | Sort-Object @{ Expression = 'Ok'; Descending = $true }, @{ Expression = 'Median'; Ascending = $true } | Select-Object -First 1
if ($best) { Write-Output "Fastest reliable resolver from this network: $($best.Name) ($($best.Median) ms median, $($best.Ok)/$($names.Count) ok)" }
'@ -OnComplete {
            if ($btnPingDns) { $btnPingDns.IsEnabled = $true }
        }
    })
}
# =============================================================================
# 13D. STARTUP PROGRAMS OPTIMIZER
# =============================================================================
$script:StartupItemsList = [System.Collections.ArrayList]::new()
$script:StartupStoreUserV2 = "HKCU:\Software\VDOWNS\DisabledStartupV2"
$script:StartupStoreMachineV2 = "HKLM:\Software\VDOWNS\DisabledStartupV2"
$script:StartupStoreLegacy = "HKCU:\Software\VDOWNS\DisabledStartup"
$script:StartupRunSources = @(
    @{ Label = "HKCU";        Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run";             Approved = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";   Store = $script:StartupStoreUserV2 },
    @{ Label = "HKLM";        Path = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Run";             Approved = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";   Store = $script:StartupStoreMachineV2 },
    @{ Label = "HKLM 32-bit"; Path = "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run"; Approved = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32"; Store = $script:StartupStoreMachineV2 }
)
$script:StartupAllowedPaths = @($script:StartupRunSources | ForEach-Object { $_.Path })

function Open-VdRegistryKey {
    param([string]$Path, [bool]$Writable = $false, [bool]$Create = $false)
    if ($Path -match '^(HKCU|HKLM):\\(.+)$') {
        $hive = if ($Matches[1] -eq 'HKCU') { [Microsoft.Win32.Registry]::CurrentUser } else { [Microsoft.Win32.Registry]::LocalMachine }
        $sub = $Matches[2]
        if ($Create) { return $hive.CreateSubKey($sub) }
        return $hive.OpenSubKey($sub, $Writable)
    }
    throw "Unsupported registry path: $Path"
}

function Set-VdRegistryValue {
    param([string]$Path, [string]$Name, $Value, [string]$Kind = 'String')
    $regKind = [Microsoft.Win32.RegistryValueKind]::String
    try { $regKind = [Microsoft.Win32.RegistryValueKind]$Kind } catch { $regKind = [Microsoft.Win32.RegistryValueKind]::String }
    if ($regKind -eq [Microsoft.Win32.RegistryValueKind]::None -or $regKind -eq [Microsoft.Win32.RegistryValueKind]::Unknown) {
        $regKind = [Microsoft.Win32.RegistryValueKind]::String
    }
    $k = Open-VdRegistryKey -Path $Path -Writable $true -Create $true
    try { $k.SetValue($Name, $Value, $regKind) } finally { if ($k) { $k.Dispose() } }
}

function Remove-VdRegistryValue {
    param([string]$Path, [string]$Name)
    $k = Open-VdRegistryKey -Path $Path -Writable $true
    if (-not $k) { return }
    try { $k.DeleteValue($Name, $true) } finally { $k.Dispose() }
}

function Test-VdStartupApprovedDisabled {
    param([string]$ApprovedPath, [string]$EntryName)
    if ([string]::IsNullOrWhiteSpace($ApprovedPath) -or [string]::IsNullOrWhiteSpace($EntryName)) { return $false }
    try {
        $k = Open-VdRegistryKey -Path $ApprovedPath -Writable $false
        if (-not $k) { return $false }
        try {
            $bytes = $k.GetValue($EntryName, $null)
            if ($bytes -is [byte[]] -and $bytes.Length -ge 1) {
                return (($bytes[0] -band 1) -eq 1)
            }
        } finally { $k.Dispose() }
    } catch { Write-Verbose "StartupApproved read skipped: $($_.Exception.Message)" }
    return $false
}

function Update-StartupList {
    if (-not $startupContainer) { return }
    $startupContainer.Children.Clear()
    $script:StartupItemsList.Clear()
    Write-AppLog "Scanning Windows startup entries..." "INFO"

    $entries = [System.Collections.ArrayList]::new()

    # Active entries: read via Win32 Registry API to preserve raw data, kind and avoid wildcard issues
    foreach ($src in $script:StartupRunSources) {
        try {
            $key = Open-VdRegistryKey -Path $src.Path -Writable $false
            if (-not $key) { continue }
            try {
                foreach ($n in $key.GetValueNames()) {
                    if ([string]::IsNullOrEmpty($n)) { continue }
                    try {
                        $raw = $key.GetValue($n, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                        $kind = $key.GetValueKind($n).ToString()
                        $tmDisabled = Test-VdStartupApprovedDisabled -ApprovedPath $src.Approved -EntryName $n
                        $isCritical = ($n -match '^(SecurityHealth|WindowsDefender|MSASCui)' -or "$raw" -match 'SecurityHealthSystray\.exe|Windows Defender')
                        [void]$entries.Add(@{
                            Name = $n; Raw = $raw; Kind = $kind; RegPath = $src.Path; Source = $src.Label
                            Disabled = $false; TaskMgrDisabled = $tmDisabled; Critical = $isCritical
                            StoreRoot = $src.Store; StoreKey = $null; Legacy = $false
                        })
                    } catch { Write-AppLog "Skipped unreadable startup entry '$n': $($_.Exception.Message)" "WARN" }
                }
            } finally { $key.Dispose() }
        } catch { Write-AppLog "Could not read startup source $($src.Path): $($_.Exception.Message)" "WARN" }
    }

    # Disabled entries (v3.4.0+): separate HKCU and HKLM stores; validate SourcePath against allow-list
    foreach ($storePath in @($script:StartupStoreUserV2, $script:StartupStoreMachineV2)) {
        if (-not (Test-Path -LiteralPath $storePath)) { continue }
        foreach ($sub in @(Get-ChildItem -LiteralPath $storePath -ErrorAction SilentlyContinue)) {
            try {
                $entryName = $sub.GetValue("EntryName")
                $srcPath = $sub.GetValue("SourcePath")
                if ([string]::IsNullOrEmpty($entryName) -or [string]::IsNullOrEmpty($srcPath)) { continue }
                if ($script:StartupAllowedPaths -notcontains $srcPath) {
                    Write-AppLog "Ignored disabled startup entry '$entryName' with disallowed origin '$srcPath'." "WARN"
                    continue
                }
                if ($sub.GetValueNames() -notcontains "Data") { continue }
                $raw = $sub.GetValue("Data", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                $kind = $sub.GetValueKind("Data").ToString()
                $label = ($script:StartupRunSources | Where-Object { $_.Path -eq $srcPath } | Select-Object -First 1).Label
                [void]$entries.Add(@{
                    Name = $entryName; Raw = $raw; Kind = $kind; RegPath = $srcPath
                    Source = $(if ($label) { $label } else { $srcPath }); Disabled = $true
                    TaskMgrDisabled = $false; Critical = $false
                    StoreRoot = $storePath; StoreKey = $sub.PSPath; Legacy = $false
                })
            } catch { Write-AppLog "Skipped corrupted startup backup entry '$($sub.PSChildName)': $($_.Exception.Message)" "WARN" }
        }
    }

    # Disabled entries written by v3.3.x and earlier (flat values, origin unknown -> HKCU Run)
    if (Test-Path -LiteralPath $script:StartupStoreLegacy) {
        try {
            $lkey = Open-VdRegistryKey -Path $script:StartupStoreLegacy -Writable $false
            if ($lkey) {
                try {
                    foreach ($n in $lkey.GetValueNames()) {
                        if ([string]::IsNullOrEmpty($n)) { continue }
                        $raw = $lkey.GetValue($n, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                        $kind = $lkey.GetValueKind($n).ToString()
                        [void]$entries.Add(@{
                            Name = $n; Raw = $raw; Kind = $kind; RegPath = $script:StartupStoreLegacy
                            Source = "HKCU (legacy)"; Disabled = $true; TaskMgrDisabled = $false; Critical = $false
                            StoreRoot = $script:StartupStoreUserV2; StoreKey = $null; Legacy = $true
                        })
                    }
                } finally { $lkey.Dispose() }
            }
        } catch { Write-AppLog "Could not read legacy startup store: $($_.Exception.Message)" "WARN" }
    }

    foreach ($entry in $entries) {
        $prop = $entry.Name
        $val = "$($entry.Raw)"
        $card = New-Object System.Windows.Controls.Border
        $card.Background = (Get-VdBrush "#161B22")
        $card.BorderBrush = (Get-VdBrush "#21262D")
        $card.BorderThickness = [System.Windows.Thickness]::new(1)
        $card.CornerRadius = [System.Windows.CornerRadius]::new(6)
        $card.Padding = [System.Windows.Thickness]::new(10, 8, 10, 8)
        $card.Margin = [System.Windows.Thickness]::new(0, 3, 0, 3)

        $grid = New-Object System.Windows.Controls.Grid
        $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
        $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = [System.Windows.GridLength]::Auto
        $grid.ColumnDefinitions.Add($c0); $grid.ColumnDefinitions.Add($c1); $grid.ColumnDefinitions.Add($c2)

        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.VerticalAlignment = "Center"
        $cb.Margin = [System.Windows.Thickness]::new(0, 0, 10, 0)
        [System.Windows.Controls.Grid]::SetColumn($cb, 0)
        [void]$grid.Children.Add($cb)

        $infoStack = New-Object System.Windows.Controls.StackPanel
        $lblN = New-Object System.Windows.Controls.TextBlock
        $warnTag = if ($entry.Critical) { "  [SECURITY / SYSTEM]" } else { "" }
        $lblN.Text = "$prop  ($($entry.Source))$warnTag"
        $lblN.FontWeight = "Bold"
        $lblN.Foreground = if ($entry.Critical) { Get-VdBrush "#D29922" } else { Get-VdBrush "#E6EDF3" }
        $lblN.FontSize = 12.5

        $lblC = New-Object System.Windows.Controls.TextBlock
        $lblC.Text = $val
        $lblC.ToolTip = "$($entry.RegPath)\$prop`n$val"
        $lblC.Foreground = (Get-VdBrush "#8B949E")
        $lblC.FontSize = 10.5
        $lblC.TextTrimming = "CharacterEllipsis"

        [void]$infoStack.Children.Add($lblN)
        [void]$infoStack.Children.Add($lblC)
        [System.Windows.Controls.Grid]::SetColumn($infoStack, 1)
        [void]$grid.Children.Add($infoStack)

        $statusBorder = New-Object System.Windows.Controls.Border
        $statusBorder.CornerRadius = [System.Windows.CornerRadius]::new(4)
        $statusBorder.Padding = [System.Windows.Thickness]::new(6, 2, 6, 2)
        $statusBorder.VerticalAlignment = "Center"
        $statusText = New-Object System.Windows.Controls.TextBlock
        $statusText.FontSize = 10
        $statusText.FontWeight = "Bold"

        if ($entry.Disabled) {
            $statusBorder.Background = (Get-VdBrush "#3D1F24")
            $statusText.Text = "DISABLED"
            $statusText.Foreground = (Get-VdBrush "#F85149")
        } elseif ($entry.TaskMgrDisabled) {
            $statusBorder.Background = (Get-VdBrush "#3B2E14")
            $statusText.Text = "DISABLED (TASK MGR)"
            $statusText.Foreground = (Get-VdBrush "#D29922")
        } else {
            $statusBorder.Background = (Get-VdBrush "#1F3D2A")
            $statusText.Text = "ENABLED"
            $statusText.Foreground = (Get-VdBrush "#3FB950")
        }
        $statusBorder.Child = $statusText
        [System.Windows.Controls.Grid]::SetColumn($statusBorder, 2)
        [void]$grid.Children.Add($statusBorder)

        $card.Child = $grid
        [void]$startupContainer.Children.Add($card)
        [void]$script:StartupItemsList.Add(@{
            Check = $cb; Name = $prop; Raw = $entry.Raw; Kind = $entry.Kind; RegPath = $entry.RegPath
            Disabled = $entry.Disabled; Critical = $entry.Critical; StoreRoot = $entry.StoreRoot
            StoreKey = $entry.StoreKey; Legacy = $entry.Legacy
        })
    }
    Write-AppLog "Found $($script:StartupItemsList.Count) startup programs." "SUCCESS"
}

if ($btnScanStartup) { $btnScanStartup.Add_Click({ Update-StartupList }) }

if ($btnDisableStartup) {
    $btnDisableStartup.Add_Click({
        $targets = @($script:StartupItemsList | Where-Object { $_.Check.IsChecked -and -not $_.Disabled })
        if ($targets.Count -eq 0) { [System.Windows.MessageBox]::Show("No enabled startup items selected.", "Info", "OK", "Information"); return }
        $critNames = @($targets | Where-Object { $_.Critical } | ForEach-Object { $_.Name })
        $critWarn = if ($critNames.Count -gt 0) { "`n`nWARNING: Selection includes Windows security/system items: $($critNames -join ', ')." } else { "" }
        $res = [System.Windows.MessageBox]::Show("Disable $($targets.Count) startup item(s)?`n`nOriginals and types are preserved in the VDOWNS DisabledStartupV2 store (HKCU for user entries, HKLM for machine entries) and can be re-enabled at any time.$critWarn", "Disable Startup Items", "YesNo", $(if ($critNames.Count -gt 0) { "Warning" } else { "Question" }))
        if ($res -ne [System.Windows.MessageBoxResult]::Yes) { return }

        $count = 0
        foreach ($item in $targets) {
            if ($script:StartupAllowedPaths -notcontains $item.RegPath) {
                Write-AppLog "Refused to disable '$($item.Name)': disallowed source '$($item.RegPath)'." "ERROR"
                continue
            }
            $storeRoot = if ($item.StoreRoot) { $item.StoreRoot } else { $script:StartupStoreUserV2 }
            $dst = Join-Path $storeRoot ([guid]::NewGuid().ToString("N"))
            try {
                New-Item -Path $dst -Force -ErrorAction Stop | Out-Null
                Set-VdRegistryValue -Path $dst -Name "EntryName" -Value $item.Name -Kind "String"
                Set-VdRegistryValue -Path $dst -Name "SourcePath" -Value $item.RegPath -Kind "String"
                Set-VdRegistryValue -Path $dst -Name "Data" -Value $item.Raw -Kind $item.Kind
                # Only remove the original once the backup copy is safely written (wildcard-safe Win32 DeleteValue)
                Remove-VdRegistryValue -Path $item.RegPath -Name $item.Name
                $count++
            } catch {
                Remove-Item -LiteralPath $dst -Recurse -Force -ErrorAction SilentlyContinue
                Write-AppLog "Could not disable '$($item.Name)': $($_.Exception.Message)" "ERROR"
            }
        }
        $lvl = if ($count -gt 0) { "SUCCESS" } else { "WARN" }
        Write-AppLog "Disabled $count of $($targets.Count) startup program(s); originals preserved in the VDOWNS store." $lvl
        Update-StartupList
    })
}

if ($btnEnableStartup) {
    $btnEnableStartup.Add_Click({
        $hkcuRun = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
        $targets = @($script:StartupItemsList | Where-Object { $_.Check.IsChecked -and $_.Disabled })
        if ($targets.Count -eq 0) { [System.Windows.MessageBox]::Show("No disabled startup items selected.", "Info", "OK", "Information"); return }
        $count = 0
        foreach ($item in $targets) {
            try {
                # Legacy entries never recorded their origin; HKCU Run is the safest place for them
                $dest = if ($item.Legacy) { $hkcuRun } else { $item.RegPath }
                if ($script:StartupAllowedPaths -notcontains $dest) {
                    Write-AppLog "Blocked re-enable of '$($item.Name)': disallowed destination '$dest'." "ERROR"
                    continue
                }
                $destKey = Open-VdRegistryKey -Path $dest -Writable $true -Create $true
                try {
                    if ($destKey.GetValueNames() -contains $item.Name) {
                        Write-AppLog "Skipped '$($item.Name)': an active entry with the same name already exists." "WARN"
                        continue
                    }
                } finally { if ($destKey) { $destKey.Dispose() } }

                Set-VdRegistryValue -Path $dest -Name $item.Name -Value $item.Raw -Kind $item.Kind
                if ($item.Legacy) {
                    Remove-VdRegistryValue -Path $script:StartupStoreLegacy -Name $item.Name
                } else {
                    Remove-Item -LiteralPath $item.StoreKey -Recurse -Force -ErrorAction SilentlyContinue
                }
                $count++
            } catch {
                Write-AppLog "Could not re-enable '$($item.Name)': $($_.Exception.Message)" "ERROR"
            }
        }
        $lvl = if ($count -gt 0) { "SUCCESS" } else { "WARN" }
        Write-AppLog "Re-enabled $count of $($targets.Count) startup program(s) at their original location." $lvl
        Update-StartupList
    })
}
# =============================================================================
# 13E. ADD CUSTOM APPLICATION DIALOG
# =============================================================================
if ($btnAddCustomApp) {
    $btnAddCustomApp.Add_Click({
        $dlg = New-Object System.Windows.Window
        $dlg.Title = "Add Custom Software to Catalog"
        $dlg.Width = 480
        $dlg.Height = 500
        $dlg.Background = (Get-VdBrush "#0D1117")
        $dlg.Foreground = (Get-VdBrush "#E6EDF3")
        $dlg.WindowStartupLocation = "CenterOwner"
        $dlg.Owner = $window
        $dlg.ResizeMode = "NoResize"

        $mainStack = New-Object System.Windows.Controls.StackPanel
        $mainStack.Margin = [System.Windows.Thickness]::new(20)

        $t = New-Object System.Windows.Controls.TextBlock
        $t.Text = "➕ Add Application to Catalog"
        $t.FontSize = 18
        $t.FontWeight = "Bold"
        $t.Foreground = (Get-VdBrush "#58A6FF")
        $t.Margin = [System.Windows.Thickness]::new(0, 0, 0, 15)
        [void]$mainStack.Children.Add($t)

        $lbl1 = New-Object System.Windows.Controls.TextBlock; $lbl1.Text = "Application Name (e.g. Tailscale)"; $lbl1.FontSize = 12; $lbl1.Foreground = (Get-VdBrush "#8B949E"); $lbl1.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)
        $txtName = New-Object System.Windows.Controls.TextBox; $txtName.Background = (Get-VdBrush "#161B22"); $txtName.Foreground = (Get-VdBrush "#E6EDF3"); $txtName.BorderBrush = (Get-VdBrush "#30363D"); $txtName.Padding = [System.Windows.Thickness]::new(8, 6, 8, 6); $txtName.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
        [void]$mainStack.Children.Add($lbl1); [void]$mainStack.Children.Add($txtName)

        $lbl2 = New-Object System.Windows.Controls.TextBlock; $lbl2.Text = "Winget Package ID (e.g. Tailscale.Tailscale)"; $lbl2.FontSize = 12; $lbl2.Foreground = (Get-VdBrush "#8B949E"); $lbl2.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)
        $txtId = New-Object System.Windows.Controls.TextBox; $txtId.Background = (Get-VdBrush "#161B22"); $txtId.Foreground = (Get-VdBrush "#E6EDF3"); $txtId.BorderBrush = (Get-VdBrush "#30363D"); $txtId.Padding = [System.Windows.Thickness]::new(8, 6, 8, 6); $txtId.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
        [void]$mainStack.Children.Add($lbl2); [void]$mainStack.Children.Add($txtId)

        $lblDesc = New-Object System.Windows.Controls.TextBlock; $lblDesc.Text = "Short Description (Optional)"; $lblDesc.FontSize = 12; $lblDesc.Foreground = (Get-VdBrush "#8B949E"); $lblDesc.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)
        $txtDesc = New-Object System.Windows.Controls.TextBox; $txtDesc.Background = (Get-VdBrush "#161B22"); $txtDesc.Foreground = (Get-VdBrush "#E6EDF3"); $txtDesc.BorderBrush = (Get-VdBrush "#30363D"); $txtDesc.Padding = [System.Windows.Thickness]::new(8, 6, 8, 6); $txtDesc.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
        [void]$mainStack.Children.Add($lblDesc); [void]$mainStack.Children.Add($txtDesc)

        $lbl3 = New-Object System.Windows.Controls.TextBlock; $lbl3.Text = "Category"; $lbl3.FontSize = 12; $lbl3.Foreground = (Get-VdBrush "#8B949E"); $lbl3.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)
        $cbCat = New-Object System.Windows.Controls.ComboBox; $cbCat.Background = (Get-VdBrush "#161B22"); $cbCat.Foreground = (Get-VdBrush "#E6EDF3"); $cbCat.Height = 34; $cbCat.Margin = [System.Windows.Thickness]::new(0, 0, 0, 10)
        $comboStyle = try { $window.FindResource("DarkComboBox") } catch { $null }
        if ($comboStyle) { $cbCat.Style = $comboStyle }
        $catNames = @($script:CatalogCategories)
        if ($catNames.Count -eq 0) { $catNames = @(($script:DefaultAppsJson | ConvertFrom-Json).PSObject.Properties.Name) }
        foreach ($catName in $catNames) { [void]$cbCat.Items.Add($catName) }
        $cbCat.SelectedIndex = 0
        [void]$mainStack.Children.Add($lbl3); [void]$mainStack.Children.Add($cbCat)

        $lbl4 = New-Object System.Windows.Controls.TextBlock; $lbl4.Text = "Official Web / GitHub URL (Optional)"; $lbl4.FontSize = 12; $lbl4.Foreground = (Get-VdBrush "#8B949E"); $lbl4.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)
        $txtUrl = New-Object System.Windows.Controls.TextBox; $txtUrl.Background = (Get-VdBrush "#161B22"); $txtUrl.Foreground = (Get-VdBrush "#E6EDF3"); $txtUrl.BorderBrush = (Get-VdBrush "#30363D"); $txtUrl.Padding = [System.Windows.Thickness]::new(8, 6, 8, 6); $txtUrl.Margin = [System.Windows.Thickness]::new(0, 0, 0, 15)
        [void]$mainStack.Children.Add($lbl4); [void]$mainStack.Children.Add($txtUrl)

        $btnGrid = New-Object System.Windows.Controls.Grid
        $bc0 = New-Object System.Windows.Controls.ColumnDefinition; $bc0.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
        $bc1 = New-Object System.Windows.Controls.ColumnDefinition; $bc1.Width = [System.Windows.GridLength]::new(10, [System.Windows.GridUnitType]::Pixel)
        $bc2 = New-Object System.Windows.Controls.ColumnDefinition; $bc2.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
        $btnGrid.ColumnDefinitions.Add($bc0); $btnGrid.ColumnDefinitions.Add($bc1); $btnGrid.ColumnDefinitions.Add($bc2)

        $btnSave = New-Object System.Windows.Controls.Button; $btnSave.Content = "SAVE TO CATALOG"; $btnSave.Background = (Get-VdBrush "#238636"); $btnSave.Foreground = [System.Windows.Media.Brushes]::White; $btnSave.FontWeight = "Bold"; $btnSave.Padding = [System.Windows.Thickness]::new(0, 10, 0, 10); $btnSave.Style = $window.Resources["RoundedBtn"]
        $btnCancel = New-Object System.Windows.Controls.Button; $btnCancel.Content = "CANCEL"; $btnCancel.Background = (Get-VdBrush "#21262D"); $btnCancel.Foreground = (Get-VdBrush "#E6EDF3"); $btnCancel.Padding = [System.Windows.Thickness]::new(0, 10, 0, 10); $btnCancel.Style = $window.Resources["RoundedBtn"]

        [System.Windows.Controls.Grid]::SetColumn($btnSave, 0); [void]$btnGrid.Children.Add($btnSave)
        [System.Windows.Controls.Grid]::SetColumn($btnCancel, 2); [void]$btnGrid.Children.Add($btnCancel)
        [void]$mainStack.Children.Add($btnGrid)

        $dlg.Content = $mainStack

        $btnCancel.Add_Click({ $dlg.Close() })

        $btnSave.Add_Click({
            $nameVal = $txtName.Text.Trim()
            $idVal = $txtId.Text.Trim()
            $descVal = $txtDesc.Text.Trim()
            $catVal = $cbCat.SelectedItem
            $urlVal = $txtUrl.Text.Trim()

            if ([string]::IsNullOrWhiteSpace($nameVal) -or [string]::IsNullOrWhiteSpace($idVal)) {
                [System.Windows.MessageBox]::Show("App Name and Winget ID are required.", "Validation Error", "OK", "Warning")
                return
            }

            if (-not (Test-VdWingetPackageId $idVal)) {
                [System.Windows.MessageBox]::Show("Invalid Winget ID. Use Publisher.Package format (e.g. Vendor.App) or a 12-character Store ID.", "Invalid ID", "OK", "Warning")
                return
            }

            if (-not [string]::IsNullOrWhiteSpace($urlVal) -and -not (Test-VdHttpUrl $urlVal)) {
                [System.Windows.MessageBox]::Show("The URL must be a valid http:// or https:// address.", "Invalid URL", "OK", "Warning")
                return
            }

            if ([string]::IsNullOrWhiteSpace($catVal)) {
                [System.Windows.MessageBox]::Show("Please choose a category.", "Validation Error", "OK", "Warning")
                return
            }

            $dup = $script:InstallList | Where-Object { "$($_.Id)".Equals($idVal, [System.StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
            if ($dup) {
                [System.Windows.MessageBox]::Show("Package ID '$idVal' is already in the catalog as '$($dup.Name)' ($($dup.Category)).", "Duplicate Entry", "OK", "Warning")
                return
            }

            try {
                $customDir = Split-Path $script:CustomAppsFile -Parent
                if (-not (Test-Path -LiteralPath $customDir)) { New-Item -ItemType Directory -Path $customDir -Force -ErrorAction Stop | Out-Null }
                $customCatalog = if (Test-Path -LiteralPath $script:CustomAppsFile) {
                    Get-Content -LiteralPath $script:CustomAppsFile -Raw -Encoding UTF8 | ConvertFrom-Json
                } else {
                    [pscustomobject]@{}
                }

                $newObj = [ordered]@{ Name = $nameVal; Id = $idVal; Desc = $(if ($descVal) { $descVal } else { $idVal }) }
                if (-not [string]::IsNullOrWhiteSpace($urlVal)) { $newObj["Url"] = $urlVal }

                if ($customCatalog.PSObject.Properties.Name -contains $catVal) {
                    $customCatalog.$catVal = @($customCatalog.$catVal) + $newObj
                } else {
                    $customCatalog | Add-Member -MemberType NoteProperty -Name $catVal -Value @($newObj)
                }

                # Atomic write via temp file to avoid corrupting custom-apps.json
                $tmpPath = "$($script:CustomAppsFile).tmp"
                $customCatalog | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $tmpPath -Encoding UTF8 -Force -ErrorAction Stop
                Move-Item -LiteralPath $tmpPath -Destination $script:CustomAppsFile -Force -ErrorAction Stop

                Write-AppLog "Custom app '$nameVal' ($idVal) added to $catVal and saved to $($script:CustomAppsFile)." "SUCCESS"
                Initialize-AppCatalog
                $dlg.Close()
                [System.Windows.MessageBox]::Show("Application '$nameVal' added to $catVal and loaded in App Center.", "App Added", "OK", "Information")
            } catch {
                Write-AppLog "Failed to save custom app: $($_.Exception.Message)" "ERROR"
                [System.Windows.MessageBox]::Show("Could not save custom application:`n$($_.Exception.Message)", "Save Failed", "OK", "Error")
            }
        })

        $dlg.ShowDialog() | Out-Null
    })
}
# =============================================================================
# 13F. WINDOWS UPDATE DEFERRAL CONTROLS
# =============================================================================
if ($btnPauseUpdates) {
    $btnPauseUpdates.Add_Click({
        $res = [System.Windows.MessageBox]::Show("Do you want to pause Windows Updates for 35 days?`n(Registry: PauseQualityUpdates, PauseFeatureUpdates & FlightSettingsMaxPauseDays)", "Pause Updates", "YesNo", "Question")
        if ($res -eq [System.Windows.MessageBoxResult]::Yes) {
            $inv = [System.Globalization.CultureInfo]::InvariantCulture
            $utcNow = [DateTime]::UtcNow
            $now = $utcNow.ToString("yyyy-MM-ddTHH:mm:ssZ", $inv)
            $end = $utcNow.AddDays(35).ToString("yyyy-MM-ddTHH:mm:ssZ", $inv)
            $wuPath = "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings"
            try {
                if (-not (Test-Path -LiteralPath $wuPath)) { New-Item -Path $wuPath -Force -ErrorAction Stop | Out-Null }
                New-ItemProperty -Path $wuPath -Name "FlightSettingsMaxPauseDays" -Value 35 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
                foreach ($pair in @(
                    @("PauseUpdatesStartTime", $now),
                    @("PauseUpdatesExpiryTime", $end),
                    @("PauseFeatureUpdatesStartTime", $now),
                    @("PauseFeatureUpdatesEndTime", $end),
                    @("PauseQualityUpdatesStartTime", $now),
                    @("PauseQualityUpdatesEndTime", $end)
                )) {
                    New-ItemProperty -Path $wuPath -Name $pair[0] -Value $pair[1] -PropertyType String -Force -ErrorAction Stop | Out-Null
                }
                Write-AppLog "Windows Updates paused for 35 days until: $end" "SUCCESS"
                [System.Windows.MessageBox]::Show("Windows Updates paused until:`n$end", "Updates Paused", "OK", "Information")
            } catch {
                Write-AppLog "Could not pause Windows Updates: $($_.Exception.Message)" "ERROR"
                [System.Windows.MessageBox]::Show("Could not pause Windows Updates:`n$($_.Exception.Message)", "Error", "OK", "Error")
            }
        }
    })
}

if ($btnResumeUpdates) {
    $btnResumeUpdates.Add_Click({
        $wuPath = "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings"
        $props = @(
            "FlightSettingsMaxPauseDays",
            "PauseUpdatesStartTime",
            "PauseUpdatesExpiryTime",
            "PauseFeatureUpdatesStartTime",
            "PauseFeatureUpdatesEndTime",
            "PauseQualityUpdatesStartTime",
            "PauseQualityUpdatesEndTime"
        )
        try {
            if (Test-Path -LiteralPath $wuPath) {
                $existing = (Get-Item -LiteralPath $wuPath -ErrorAction Stop).GetValueNames()
                foreach ($p in $props) {
                    if ($existing -contains $p) {
                        Remove-ItemProperty -LiteralPath $wuPath -Name $p -Force -ErrorAction Stop
                    }
                }
            }
            Write-AppLog "Windows Updates resumed. Standard automatic checks active." "SUCCESS"
            [System.Windows.MessageBox]::Show("Windows Updates resumed to normal automatic checks.", "Updates Resumed", "OK", "Information")
        } catch {
            Write-AppLog "Could not resume Windows Updates: $($_.Exception.Message)" "ERROR"
            [System.Windows.MessageBox]::Show("Could not resume Windows Updates:`n$($_.Exception.Message)", "Error", "OK", "Error")
        }
    })
}
# 14. LIVE HARDWARE TELEMETRY & CONSOLE DRAWER
# =============================================================================

# A. Collapsible Log Drawer & Copy Handler
if ($btnToggleLog -and $logPanelGrid) {
    $script:logExpanded = $false
    $btnToggleLog.Add_Click({
        if ($script:logExpanded) {
            $logPanelGrid.Height = 32
            $logBox.Visibility = "Collapsed"
            $btnToggleLog.Content = "▲ Expand"
            $script:logExpanded = $false
        } else {
            $logPanelGrid.Height = 160
            $logBox.Visibility = "Visible"
            $btnToggleLog.Content = "▼ Collapse"
            $script:logExpanded = $true
        }
    })
}

if ($btnCopyLog -and $logBox) {
    $btnCopyLog.Add_Click({
        try {
            if (-not [string]::IsNullOrEmpty($logBox.Text)) {
                [System.Windows.Clipboard]::SetText($logBox.Text)
                Write-AppLog "Activity logs copied to clipboard." "SUCCESS"
            }
        } catch { Write-AppLog "Could not copy the log to the clipboard: $($_.Exception.Message)" "WARN" }
    })
}

if ($btnClearLog -and $logBox) {
    $btnClearLog.Add_Click({
        $logBox.Clear()
        $script:LogLineCount = 0
        $script:LogErrorCount = 0
        if ($lblLogCount) {
            $lblLogCount.Text = "CLEARED"
            $lblLogCount.Foreground = Get-VdBrush "#58A6FF"
        }
    })
}

# B. Live Hardware Telemetry Engine
try {
    $cv = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction SilentlyContinue
    $prodName = if ($cv) { $cv.ProductName } else { $null }
    $dispVer  = if ($cv) { $cv.DisplayVersion } else { $null }
    $buildNum = if ($cv -and $cv.CurrentBuildNumber) { [int]$cv.CurrentBuildNumber } else { 0 }
    # Windows 11 keeps ProductName as "Windows 10 ..." for app-compat; correct it from build number
    if ($prodName -and $buildNum -ge 22000) { $prodName = $prodName -replace 'Windows 10', 'Windows 11' }
    if ($lblOsInfo) {
        $verPart = if (-not [string]::IsNullOrWhiteSpace($dispVer)) { " ($dispVer)" } else { "" }
        $lblOsInfo.Text = if ($prodName) { "$prodName$verPart" } else { "Windows 10/11" }
    }
} catch {
    if ($lblOsInfo) { $lblOsInfo.Text = "Windows 10/11" }
}

$script:SystemDriveLetter = if ($env:SystemDrive) { $env:SystemDrive.TrimEnd(':') } else { "C" }
$script:telemetryTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:telemetryTimer.Interval = [TimeSpan]::FromSeconds(3.5)
$script:telemetryTimer.Add_Tick({
    try {
        if ('NativeSysInfo' -as [type]) {
            # 1. Native Win32 RAM Telemetry (0.01ms execution, zero RPC/WMI overhead)
            $mem = [NativeSysInfo]::GetMemory()
            if ($mem -and $mem.ullTotalPhys -gt 0) {
                $totalGB = [math]::Round($mem.ullTotalPhys / 1GB, 1)
                $availGB = [math]::Round($mem.ullAvailPhys / 1GB, 1)
                $usedGB  = [math]::Round($totalGB - $availGB, 1)
                $ramPct  = [int]$mem.dwMemoryLoad
                if ($lblRamPct) { $lblRamPct.Text = "${usedGB}/${totalGB} GB (${ramPct}%)" }
                if ($pbRam) { $pbRam.Value = $ramPct }
            }

            # 3. Native Win32 CPU Load Telemetry (0.01ms GetSystemTimes, zero thread stalls)
            $load = [NativeSysInfo]::GetCpuLoad()
            if ($lblCpuPct) { $lblCpuPct.Text = "${load} %" }
            if ($pbCpu) { $pbCpu.Value = $load }
        }

        # 2. Targeted System Drive Telemetry (Direct query without enumerating removable/network drives)
        $sysDrive = New-Object System.IO.DriveInfo($script:SystemDriveLetter)
        if ($sysDrive.IsReady -and $sysDrive.TotalSize -gt 0) {
            $dFreeGB  = [math]::Round($sysDrive.AvailableFreeSpace / 1GB, 1)
            $dTotalGB = [math]::Round($sysDrive.TotalSize / 1GB, 1)
            $dUsedGB  = [math]::Round($dTotalGB - $dFreeGB, 1)
            $dPct     = [math]::Min(100, [math]::Max(0, [int](($dUsedGB / $dTotalGB) * 100)))
            if ($lblDiskPct) { $lblDiskPct.Text = "${dFreeGB} GB free" }
            if ($pbDisk) { $pbDisk.Value = $dPct }
        }
    } catch { Write-Verbose "Telemetry tick skipped: $($_.Exception.Message)" }   # runs every 3.5 s: never log
})
$script:telemetryTimer.Start()

# Initial logs
Write-AppLog "VDOWNS PRIME v$($script:VdownsVersion) (Fluent UI Edition) initialized." "INFO"
Write-AppLog "Hardware-accelerated WPF subsystem online." "SUCCESS"
if ($script:NativeSysInfoError) {
    Write-AppLog "Native CPU/RAM telemetry unavailable: $($script:NativeSysInfoError)" "WARN"
}
try {
    $wr = Invoke-VdNative 'winget.exe' @('--version') 'UTF8' 5000
    if ($wr.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($wr.Output)) {
        Write-AppLog "Winget detected: $($wr.Output.Trim())" "INFO"
    } else {
        Write-AppLog "Winget did not report a version (exit code $($wr.ExitCode)). App Center installs may fail." "WARN"
    }
} catch { Write-AppLog "Winget not found! App Center installs require App Installer (winget)." "WARN" }
Update-HealthScoreUI

# Elevated with a different (admin) account? Then every HKCU tweak, backup and startup change
# lands in that account's profile, not in the signed-in user's.
try {
    $desktopUser = (Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).UserName
    $runAsUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    if ($desktopUser -and $runAsUser -and $desktopUser -ne $runAsUser) {
        Write-AppLog "Running as '$runAsUser' but the signed-in user is '$desktopUser'. Per-user settings will apply to '$runAsUser'." "WARN"
        if (-not $script:SmokeTest) { [System.Windows.MessageBox]::Show("VDOWNS PRIME is running as '$runAsUser', but the signed-in desktop user is '$desktopUser'.`n`nPer-user changes (dark mode, Explorer options, startup items, developer backups) will apply to '$runAsUser', not to '$desktopUser'.", "Different User Account", "OK", "Warning") | Out-Null }
    }
} catch { Write-Verbose "Signed-in user check skipped: $($_.Exception.Message)" }
Write-AppLog "System Architect is ready. Select a category from the sidebar to begin." "SUCCESS"

# 15. SHOW WINDOW
# =============================================================================
if ($window) {
    $window.Add_Closing({
        param($s, $e)
        $null = $s
        if (-not $script:SmokeTest -and $script:ActiveTasks.Count -gt 0) {
            $res = [System.Windows.MessageBox]::Show(
                "$($script:ActiveTasks.Count) background task(s) are still running.`nClosing now will stop tracking them. Exit anyway?",
                "Tasks Running", "YesNo", "Warning")
            if ($res -ne [System.Windows.MessageBoxResult]::Yes) {
                $e.Cancel = $true
            }
        }
    })
    $window.Add_Closed({
        if ($script:telemetryTimer) { $script:telemetryTimer.Stop() }
        foreach ($st in @($script:ActiveTasks)) {
            try { if ($st.Timer) { $st.Timer.Stop() } } catch { Write-Verbose "Timer stop skipped." }
            try { if ($st.PS) { $st.PS.BeginStop($null, $null) } } catch { Write-Verbose "PS stop skipped." }
        }
        $script:ActiveTasks.Clear()
    })
}
if ($script:SmokeTest) {
    $window.Add_ContentRendered({
        $errLines = @($logBox.Text -split "`r?`n" | Where-Object { $_ -match '\[ERROR\]' })
        $report = @(
            "SMOKE_OK version=$($script:VdownsVersion) ps=$($PSVersionTable.PSVersion) controls=$($script:Controls.Count) apps=$($script:InstallList.Count) tweaks=$($script:TweakList.Count) debloat=$($script:DebloatList.Count) features=$($script:FeatureList.Count) chips=$((Get-UIElement 'filterChipsPanel').Children.Count) logErrors=$($errLines.Count)"
            "--- activity log ---"
            $logBox.Text
        )
        Set-Content -Path $script:SmokeReport -Value $report -Encoding UTF8
        $window.Close()
    })
}
$window.ShowDialog() | Out-Null

} catch {
    if ($script:SmokeTest) {
        Set-Content -Path $script:SmokeReport -Value "SMOKE_FAIL line=$($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" -Encoding UTF8
        exit 1
    }
    [System.Windows.MessageBox]::Show(
        "Critical Error Occurred:`n$($_.Exception.Message)`n`nLine: $($_.InvocationInfo.ScriptLineNumber)",
        "VDOWNS PRIME Error", "OK", "Error")
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Line: $($_.InvocationInfo.ScriptLineNumber)" -ForegroundColor Yellow
}
