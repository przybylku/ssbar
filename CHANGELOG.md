# Changelog

## v0.1.3 — 2026-12-03

- **Root-caused the EQ audio corruption** (echo/overlapping sounds on the
  Arctis 7+): the `0x33` EQ write itself resets the DSP whenever it lands
  while audio is streaming — a firmware limitation (the official SSE software
  behaves the same). Applying EQ while playback is paused is 100% safe.
  Verified with a phased on-hardware experiment (scripts/eq-audio-test.sh):
  EQ live during playback breaks, EQ live while paused clean, sidetone and
  status reads clean.
- **SSBar now waits for a pause automatically**: the app detects active
  playback on the Arctis via CoreAudio (`DeviceIsRunningSomewhere`) and holds
  EQ/save commands until the stream stops, with an inline
  "Audio is playing" notice and an "Apply anyway" escape hatch.
- Headset writes are live-only by default (`--save` flag persists
  explicitly); flash saves are never issued mid-playback.
- CLI flags renamed accordingly: `sscore eq/sidetone/inactive --save`.

## v0.1.2 — 2026-12-03

- **Dropdown redesign**: fixed-width label column so every control row
  aligns, device cards with icon badges, charging bolt inline with the
  device name, ChatMix shown as two clean GAME/CHAT bars, segmented
  pickers for polling/sleep/EQ, tidier custom-EQ grid and a reorganized
  footer (login toggle + clock on one line, errors + buttons on the next).

## v0.1.1 — 2026-12-03

- **Proper DMG installer**: Applications symlink, README-FIRST.txt with
  install + Gatekeeper instructions, styled Finder window (headless layout
  via dmgbuild — no AppleScript, works the same locally and in CI).
- **Release workflow is notarization-ready**: define the Apple Developer ID
  secrets listed in the README and every release is signed, notarized and
  stapled automatically (until then releases are ad-hoc signed and Gatekeeper
  shows an "Open Anyway" path on first launch).
- CI now builds and verifies the DMG layout on every push/PR.

## v0.1.0 — 2026-12-03

First public release.

- `sscore` — Rust HID core + CLI: status/battery (JSON), DPI presets with
  per-axis X/Y, polling rate, sidetone, 10-band EQ (presets + custom),
  auto-sleep, save-to-flash, and a `listen` mode streaming ChatMix dial and
  DPI-button events as JSON lines. Cross-process device lock, settle delay
  after writes, unit tests for the DPI/EQ byte encodings.
- `ssbar` — macOS menu bar app (no Dock icon): battery indicators for the
  Rival 3 Wireless Gen 2 and Arctis 7+, live ChatMix display, DPI/polling/
  sidetone/EQ/sleep controls, launch-at-login. Commands are serialized and
  debounced to protect playback (rapid EQ writes used to corrupt audio on
  the Arctis 7+).
- `scripts/build-app.sh` — builds both parts and bundles `SSBar.app`
  (ad-hoc signed) without Xcode.
- GitHub Actions: CI (cargo test + swiftc build) and release workflow that
  produces a DMG on every `v*` tag.

Supported hardware: SteelSeries Rival 3 Wireless Gen 2 (1038:1872) and
Arctis 7+ (1038:220e, plus PS5/Xbox/Destiny variants).
