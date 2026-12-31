<#
.SYNOPSIS
    Fixes the 0.5-3 second per-app / Volume Mixer volume slider delay on Razer
    headsets using THX Spatial Audio V3 APO (THXOutAPO-*-v3.dll), while keeping
    THX Spatial Audio, EQ, and Razer Synapse controls working.

.DESCRIPTION
    THX V3 APO loads both SFX (CVSOutAPOSFXHost) and MFX (CVSOutAPOMFXHost).
    MFXHost hardcodes m_mixerBypassActive = true, routing streams around the
    Windows Audio Mixer via THXMixerBypassConnection and polling per-app volume
    using a sentinel pulse up to every 300 blocks (~3 seconds).

    The same Microsoft-signed THX APO driver already registers a sibling class,
    CVSOutAPOMFXOffload ({E6769B7D-B58F-45CA-B6F2-964B83EDCB76}), with identical
    THX/EQ processing except m_isOffload = true (m_mixerBypassActive = false).

    This script safely verifies MFXOffload is registered on your system, backs up
    your existing FxProperties, removes SFX, switches MFX to MFXOffload using
    standard SetValue permissions (no ACL/ownership changes), and restarts Audiosrv.

.PARAMETER Mode
    Apply   - Applies the zero-delay MFXOffload fix to all matching THX endpoints.
    Restore - Restores the default Razer/THX SFX + MFXHost configuration.
    Status  - Displays current status of all THX endpoints without making changes.

.EXAMPLE
    .\Fix-THXVolumeDelay.ps1 -Mode Apply
    .\Fix-THXVolumeDelay.ps1 -Mode Restore
    .\Fix-THXVolumeDelay.ps1 -Mode Status
#>
[CmdletBinding()]
param(
    [ValidateSet("Apply", "Restore", "Status")]
    [string]$Mode = "Apply",

    [switch]$NoPause
)

$ErrorActionPreference = "Stop"

# Auto-elevate via UAC when Apply or Restore is requested without admin rights
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if ($Mode -ne "Status" -and -not $isAdmin) {
    $argsList = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Mode $Mode"
    if ($NoPause) { $argsList += " -NoPause" }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $argsList
    exit
}

$RenderRoot      = "SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render"
$ApoClassRoot    = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{5989fce8-9cd0-467d-8a6a-5419e31529d4}"

$KeyDisplay      = "{b725f130-47ef-101a-a5f1-02608c9eebac},10"
$KeySfxClsid     = "{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},13"
$KeySfxMode      = "{d3993a3f-99c2-4402-b5ec-a92a0367664b},5"
$KeyMfxClsid     = "{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},14"
$KeyHostSwd      = "{68650828-ca0f-4196-9096-5f50931af10a},100"
$KeyOffloadSwd   = "{e6769b7d-b58f-45ca-b6f2-964b83edcb76},100"

$ClsidSfxHost    = "{C792E395-BD30-472D-9A2F-2783D7FAF812}"
$ClsidMfxHost    = "{68650828-CA0F-4196-9096-5F50931AF10A}"
$ClsidMfxOffload = "{E6769B7D-B58F-45CA-B6F2-964B83EDCB76}"
$ModeDefault     = "{C18E2F7E-933D-4965-B7D1-1EEF228D2AF3}"

function Test-ThxOffloadRegistered {
    if (-not (Test-Path $ApoClassRoot)) { return $false }
    $found = $false
    Get-ChildItem $ApoClassRoot -ErrorAction SilentlyContinue | ForEach-Object {
        $offloadPath = Join-Path $_.PSPath "AudioEngine\AudioProcessingObjects\$ClsidMfxOffload"
        if (Test-Path $offloadPath) { $found = $true }
    }
    return $found
}

function Get-ThxEndpoints {
    $results = @()
    Get-ChildItem "HKLM:\$RenderRoot" -ErrorAction SilentlyContinue | ForEach-Object {
        $guid = $_.PSChildName
        $fxPath = "$($_.PSPath)\FxProperties"
        if (-not (Test-Path $fxPath)) { return }

        $fx = Get-ItemProperty $fxPath -ErrorAction SilentlyContinue
        $swd = $fx.$KeyHostSwd
        if (-not $swd) { return }

        $mfxVal = ($fx.$KeyMfxClsid -join ",")
        $sfxVal = ($fx.$KeySfxClsid -join ",")
        if ($mfxVal -match [regex]::Escape($ClsidMfxHost) -or $mfxVal -match [regex]::Escape($ClsidMfxOffload)) {
            $state = (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).DeviceState
            $results += [PSCustomObject]@{
                Guid       = $guid
                State      = if ($state -eq 1) { "Active" } else { "Inactive ($state)" }
                Name       = $fx.$KeyDisplay
                HostSwd    = $swd
                Sfx        = $sfxVal
                Mfx        = $mfxVal
                OffloadSwd = [bool]$fx.$KeyOffloadSwd
            }
        }
    }
    return $results
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Razer / THX Spatial Audio V3 - Volume Delay Fix ($Mode)" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan

$endpoints = Get-ThxEndpoints
if ($endpoints.Count -eq 0) {
    Write-Host "No compatible THX V3 APO render endpoints were found." -ForegroundColor Yellow
    Write-Host "Make sure your Razer headset + THX drivers are installed."
    if (-not $NoPause) { Read-Host "`nPress Enter to exit" }
    exit 1
}

if ($Mode -eq "Status") {
    $endpoints | Format-Table Name, State, @{N="Mode";E={ if ($_.Mfx -match [regex]::Escape($ClsidMfxOffload)) { "FIXED (MFXOffload)" } else { "DEFAULT (MFXHost+SFX)" } }}, Guid -AutoSize
    Write-Host "MFXOffload CLSID registered in driver store: $(Test-ThxOffloadRegistered)"
    if (-not $NoPause) { Read-Host "`nPress Enter to exit" }
    exit 0
}

if ($Mode -eq "Apply") {
    if (-not (Test-ThxOffloadRegistered)) {
        Write-Host "ABORTED: Signed THX MFXOffload CLSID ($ClsidMfxOffload) is not registered on this PC." -ForegroundColor Red
        Write-Host "Your headset may use a different THX APO version. No changes were made."
        if (-not $NoPause) { Read-Host "`nPress Enter to exit" }
        exit 1
    }

    $backupDir = Join-Path $PSScriptRoot "backups"
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null

    foreach ($ep in $endpoints) {
        $backupFile = Join-Path $backupDir "backup_$($ep.Guid).reg"
        if (-not (Test-Path $backupFile) -and ($ep.Mfx -match [regex]::Escape($ClsidMfxHost))) {
            reg.exe export "HKLM\$RenderRoot\$($ep.Guid)\FxProperties" $backupFile /y | Out-Null
            Write-Host "[BACKUP]  Saved original registry to $backupFile" -ForegroundColor DarkGray
        }

        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(
            "$RenderRoot\$($ep.Guid)\FxProperties",
            [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree,
            [System.Security.AccessControl.RegistryRights]::SetValue
        )
        $key.DeleteValue($KeySfxClsid, $false)
        $key.DeleteValue($KeySfxMode, $false)
        $key.SetValue($KeyMfxClsid, [string[]]@($ClsidMfxOffload), [Microsoft.Win32.RegistryValueKind]::MultiString)
        $key.SetValue($KeyOffloadSwd, $ep.HostSwd, [Microsoft.Win32.RegistryValueKind]::String)
        $key.Close()
        Write-Host "[APPLIED] $($ep.Name) [$($ep.State)] ($($ep.Guid))" -ForegroundColor Green
    }
}
elseif ($Mode -eq "Restore") {
    foreach ($ep in $endpoints) {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(
            "$RenderRoot\$($ep.Guid)\FxProperties",
            [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree,
            [System.Security.AccessControl.RegistryRights]::SetValue
        )
        $key.SetValue($KeySfxClsid, [string[]]@($ClsidSfxHost), [Microsoft.Win32.RegistryValueKind]::MultiString)
        $key.SetValue($KeySfxMode, [string[]]@($ModeDefault), [Microsoft.Win32.RegistryValueKind]::MultiString)
        $key.SetValue($KeyMfxClsid, [string[]]@($ClsidMfxHost), [Microsoft.Win32.RegistryValueKind]::MultiString)
        $key.DeleteValue($KeyOffloadSwd, $false)
        $key.Close()
        Write-Host "[RESTORED] $($ep.Name) [$($ep.State)] ($($ep.Guid))" -ForegroundColor Yellow
    }
}

Write-Host ""
Write-Host "Restarting Windows Audio Service (Audiosrv)..." -ForegroundColor Cyan
Restart-Service -Name Audiosrv -Force
Start-Sleep -Seconds 2
Write-Host "Done! ($($endpoints.Count) endpoint(s) updated)" -ForegroundColor Green
Write-Host "Tip: Pause & resume playback (or restart Spotify/browser) to open a fresh audio stream."

if (-not $NoPause) { Read-Host "`nPress Enter to exit" }
