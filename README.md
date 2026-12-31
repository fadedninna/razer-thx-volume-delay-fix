# Razer / THX Spatial Audio V3 — Per-App Volume Delay Fix

Fixes the annoying **0.5–3 second volume slider delay** in Spotify, YouTube/browsers, and Windows Volume Mixer on Razer headsets using **THX Spatial Audio V3 APO** (`THXOutAPO-SSE2-v3.dll`) — **without** disabling Windows Audio Enhancements, **without** patching any binaries, and **while keeping THX Spatial Audio + EQ + Synapse 4 controls working**.

---

## Symptoms

- Adjusting **Windows Master Volume** (taskbar slider / headset wheel / keyboard media keys) is **instant**.
- Adjusting **in-app volume** (Spotify, YouTube, Discord, etc.) or **Windows Volume Mixer** (per-app slider) lags randomly by **0.5 to 3 seconds**.
- Happens in **both** THX Spatial Audio mode and Stereo mode as long as Windows *Audio Enhancements* (`THX Spatial Audio`) is enabled.

---

## Root Cause (from `THXOutAPO-SSE2-v3.dll`)

Razer's THX V3 APO driver installs two Audio Processing Objects on the headset endpoint:

1. **SFX** (`CVSOutAPOSFXHost`, `{C792E395-BD30-472D-9A2F-2783D7FAF812}`) — runs *before* the Windows Audio Mixer.
2. **MFX** (`CVSOutAPOMFXHost`, `{68650828-CA0F-4196-9096-5F50931AF10A}`) — runs *after* the Windows Audio Mixer.

Inside `CVSOutAPOMFXBase`, `m_mixerBypassActive` is hardcoded to `!m_isOffload`:

- `CVSOutAPOSFXHost` routes per-app audio through a private `THXMixerBypassConnection` tunnel **around** the Windows Mixer directly to `CVSOutAPOMFXHost`.
- Because the Windows Mixer is bypassed, `MFXHost` cannot directly apply per-app session volume (`ISimpleAudioVolume`). Instead, `SFX` injects a periodic sentinel pulse through the Windows Mixer to measure `m_streamVolume`.
- That polling interval is hardcoded in `THXOutAPO-SSE2-v3.dll`:
  - `THX_MIXERBYPASS_INDEX_SENTINEL_INTERVAL_BLOCKS_MIN = 10` (~100 ms)
  - `THX_MIXERBYPASS_INDEX_SENTINEL_INTERVAL_BLOCKS_MAX = 300` (**~3.0 seconds**)
- When idle, the interval backs off toward 300 blocks, causing every per-app volume adjustment to wait 0.5–3 seconds for the next sentinel probe. Meanwhile, Windows Master Volume runs *after* MFX on the hardware endpoint, so it stays instant.

---

## The Fix

The **exact same official Microsoft-signed `THXOutAPO-SSE2-v3.dll`** already registers a sibling class in `THXRTAPO.inf`:

- **`CVSOutAPOMFXOffload` (`{E6769B7D-B58F-45CA-B6F2-964B83EDCB76}`)**

Its vtables for `IAudioProcessingObject`, `IAudioProcessingObjectRT`, and `IAudioProcessingObjectConfiguration` are **100% identical** to `CVSOutAPOMFXHost` — the only difference is `m_isOffload = true`, which sets **`m_mixerBypassActive = false`**.

By removing the `SFX` entries and switching `MFX` to `CVSOutAPOMFXOffload` in the endpoint's `FxProperties` registry key (using standard `SetValue` rights — no ACL/ownership edits, no unsigned binaries):

- `MixerBypass` and the 3-second sentinel polling loop are completely skipped.
- Audio flows normally through the Windows Audio Mixer (**instant 0 ms per-app & Spotify volume**) and straight into `THXSignalFlow` (**THX Spatial Audio, EQ, Bass Boost, and Razer Synapse controls all keep working**).

---

## How to Use

1. Download **`razer-thx-volume-delay-fix-v1.0.0.zip`** from [Releases](https://github.com/fadedninna/razer-thx-volume-delay-fix/releases/latest) (or click **`<> Code` → `Download ZIP`**) and extract the folder.
2. Double-click **`Apply-Fix.bat`** (or run `.\Fix-THXVolumeDelay.ps1 -Mode Apply` in PowerShell).
3. Accept the Administrator (UAC) prompt. The script will:
   - Verify `CVSOutAPOMFXOffload` is officially registered on your machine (aborts safely if not).
   - Export original `.reg` backups into the `backups\` folder.
   - Update all detected THX V3 endpoints (wired USB + 2.4 GHz wireless dongle).
   - Restart `Audiosrv` (Windows Audio Service).
4. Pause & resume playback (or restart Spotify/browser) so it opens a fresh audio stream.

### How to Revert

Double-click **`Restore-Default.bat`** (or run `.\Fix-THXVolumeDelay.ps1 -Mode Restore`).

### Check Status

```powershell
.\Fix-THXVolumeDelay.ps1 -Mode Status
```

---

## Trade-offs & Notes

- **7.1 Multi-Channel Games:** The original `MixerBypass` tunnel exists so 5.1/7.1 game streams can pass 8 channels past Windows's 2-channel stereo mixer into THX MFX. With `MFXOffload`, Windows mixes streams to stereo first and THX MFX spatializes from stereo. For music/Spotify/YouTube/Discord (already stereo) there is zero loss; if you notice any difference in 7.1 games, you can revert in one click with `Restore-Default.bat`.
- **New USB Ports / Driver Updates:** If you plug your headset/dongle into a new USB port or Razer updates the THX driver, Windows creates/resets `FxProperties`. Just run `Apply-Fix.bat` again.
- **Tested on:** Windows 11 x64 + Razer Synapse 4 + Razer BlackShark V2 HyperSpeed (USB & 2.4 GHz) + THX APO `3.2.3.0` (`THXOutAPO-SSE2-v3.dll`). Should work on any Razer headset using the same THX V3 APO driver family.

## License

MIT
