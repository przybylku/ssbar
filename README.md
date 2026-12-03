# SSBar — SteelSeries control for the macOS menu bar

Monitor and drive your SteelSeries gear from the macOS menu bar **without the
SteelSeries GG app**. No kernel drivers involved — the devices speak plain
HID, and this project is a regular user-space application.

![status: works on my machine](https://img.shields.io/badge/status-works%20on%20my%20machine-success)
![platform: macOS 13+](https://img.shields.io/badge/platform-macOS%2013%2B-blue)
![license: MIT](https://img.shields.io/badge/license-MIT-green)

## Supported devices

| Device | VID:PID | Features |
|---|---|---|
| Rival 3 Wireless Gen 2 (2.4 GHz) | `1038:1872` | battery, DPI (up to 5 presets, separate X/Y), polling rate, save to mouse |
| Arctis 7+ (+ PS5/Xbox/Destiny variants) | `1038:220e` | battery (4 levels), live ChatMix, sidetone, 10-band EQ, auto-sleep, save to headset |

## How it works

```
sscore/   Rust: the HID protocol core + CLI + JSON API (usable standalone!)
ssbar/    Swift: the menu bar app (MenuBarExtra agent, no Dock icon)
scripts/build-app.sh  builds both and assembles SSBar.app — no Xcode required
RESEARCH.md           reverse-engineering notes and protocol sources
```

The app embeds the `sscore` binary in its bundle and talks to it via JSON.
Device writes are serialized (a single worker with spacing between reports +
a cross-process lock in sscore) because the Arctis DSP glitches when HID
reports land back-to-back while audio is streaming.

## Install

1. Download `SSBar-<version>.dmg` from [releases](../../releases) and open it.
2. Drag **SSBar** onto the **Applications** shortcut in the DMG window.
3. Launch SSBar from Applications — its icon (headphones) appears in the
   menu bar. Enable **Launch at login** in the dropdown if you want.

### First launch is blocked by Gatekeeper

Release builds are currently **ad-hoc signed and not notarized**, so after a
browser download macOS shows *"Apple could not verify SSBar is free of
malware"*. To proceed, either:

- open **System Settings → Privacy & Security**, scroll down to the
  *"SSBar was blocked"* notice and click **Open Anyway**; or
- run this in Terminal:

  ```bash
  xattr -dr com.apple.quarantine /Applications/SSBar.app
  ```

Both are the standard, documented ways to run un-notarized open-source apps;
nothing is modified on your system beyond clearing the quarantine flag.

### Releases & notarization

Notarization requires a paid Apple Developer ID (US$99/year). The release
workflow is already **notarization-ready**: once the repo secrets below are
configured, every `v*` release is signed with a Developer ID, notarized and
stapled automatically — and the Gatekeeper warning disappears for everyone.

| Secret | Value |
|---|---|
| `APPLE_CERTIFICATE_BASE64` | base64 of the "Developer ID Application" `.p12` |
| `APPLE_CERTIFICATE_PASSWORD` | password of that `.p12` |
| `APPLE_DEVELOPER_ID_NAME` | e.g. `Developer ID Application: Jakub (AB12CD34EF)` |
| `APPLE_ID` | Apple ID of the developer account |
| `APPLE_APP_PASSWORD` | app-specific password for notarytool |
| `APPLE_TEAM_ID` | team ID |

## Build from source

Requires the Swift compiler from Command Line Tools (Xcode is *not* needed)
and Rust:

```bash
brew install rust
./scripts/build-app.sh
open build/SSBar.app
```

## CLI (sscore)

```bash
sscore status                          # battery + chatmix of both devices
sscore dpi "800:800, 1600:1600"       # DPI (live), up to 5 presets, "X:Y" or plain
sscore polling 1000                   # 125/250/500/1000 Hz (live)
sscore save mouse                      # persist mouse settings to flash
sscore sidetone 2                     # sidetone 0-3 (auto-saved)
sscore eq --preset bass                # flat/bass/smile/focus
sscore eq --custom "3.5,4,1,-1.5,-1.5,-1,-1,-1,-1,5.5"   # 10 bands, dB, 0.5 steps
sscore eq --preset bass --no-save      # live only, no flash write
sscore inactive 30                    # auto-sleep in minutes (0-90)
sscore save headset
sscore listen                          # live events (JSON lines): chatmix, DPI button
```

Mouse changes are **live only** (they never touch flash) until you run
`save mouse`. Headset setters persist automatically after each change —
exactly what SteelSeries GG does.

## Known limitations

- **Arctis 7+ firmware quirk (documented, worked around):** writing the EQ
  while audio is streaming corrupts playback (echo/overlapping sounds) until
  the headset is power-cycled. SSBar detects active playback via CoreAudio
  and defers EQ/save writes until the stream stops; `Apply anyway` is
  available if you really want it now. Applying EQ while paused is safe.
- Arctis 7+ reports battery in 5 discrete levels (0-4) — a firmware limit.
- No read-back of sidetone/DPI — the GUI starts from defaults.
- Mouse illumination (zone colors) is not reverse-engineered for the wireless
  Gen 2 yet (see RESEARCH.md for the methodology).
- Hot-plug is detected via the 45 s poll + a re-poll on system wake.

## Disclaimer — read this

**This software is unofficial and not affiliated with or endorsed by
SteelSeries.** It talks to your hardware over a reverse-engineered protocol.
It comes with **absolutely no warranty** (see the MIT license) and **you use
it entirely at your own risk.** The authors are **not responsible for any
damaged, bricked, or otherwise broken hardware**, data loss, or any other
consequences of using this software. Flash-save commands (`save`) are used
sparingly by design, but they do write to the device's persistent memory.

Recovery paths if anything goes wrong: mouse — hold both main buttons while
plugging it in to factory-reset; headset — re-pair via the dongle button.

## Credits

- [rivalcfg](https://github.com/flozz/rivalcfg) — Rival 3 Wireless Gen 2 protocol
- [HeadsetControl](https://github.com/Sapd/HeadsetControl) — Arctis 7+ protocol
- [alloyctl](https://alloy.szymon-wilczek.me/protocol/steelseries-rival3-gen2.html) — hardware-verified Rival 3 Gen 2 command map

## License

MIT — see [LICENSE](LICENSE).
