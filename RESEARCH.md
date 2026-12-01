# SteelSeries GG — reverse engineering on macOS

Research: driving a SteelSeries mouse (Rival 3 Wireless Gen 2) and headset
(Arctis 7+) from our own macOS software, without the SteelSeries GG app.

## TL;DR

**It works — and it's much easier than it sounds.**

1. **No kernel driver needed.** Both devices communicate over plain HID
   (USB interrupt IN/OUT). On macOS, user-space IOKit is enough (via e.g.
   `hidapi`, Swift `IOHIDManager`, or the Rust `hidapi` crate).
   No DriverKit / kext required.
2. **The protocols are already largely reverse-engineered** by open-source
   projects:
   - mouse: **rivalcfg** (DPI, polling rate, buttons, battery) + **alloyctl**
     (a full hardware-verified command map for the wired Gen 2 sibling)
   - headset: **HeadsetControl** (sidetone, battery, chatmix, EQ, inactive time)
3. **The proof-of-concept works on this Mac** — `poc/probe.py` reads the
   battery of both devices without root and without GG running in the
   background:

   ```
   Rival 3 Wireless Gen 2: battery: 59%  charging=False
   Arctis 7+: offline=False battery=25% (raw 1/4) game=84 chat=100
   ```

---

## Devices (verified locally)

| Device | VID | PID | HID interfaces | Role |
|---|---|---|---|---|
| Rival 3 Wireless Gen 2 (2.4 GHz mode) | `0x1038` | `0x1872` | iface 0: mouse (usage 0x01), iface 1: keyboard/media (0x0C), iface 2: vendor events (`0xFF00`), iface 3: **configuration** (`0xFFC0`) | config on iface 3 |
| Arctis 7+ (USB dongle) | `0x1038` | `0x220E` | iface 3: **control** (`0xFFC0`), iface 4: consumer (0x0C), iface 5: vendor events (`0xFF00`) | control on iface 3, events on 5 |

Arctis 7+ family PIDs per HeadsetControl: `0x220e` (7+), `0x2212` (PS5),
`0x2216` (Xbox), `0x2236` (Destiny).

---

## Protocol: Rival 3 Wireless Gen 2 (1038:1872)

Source: `rivalcfg/devices/rival3_wireless_gen2.py`. Everything goes as
**64-byte HID output reports** on interface 3; the first byte is the report ID
(`0x00`, unnumbered reports), the rest is the payload, zero-padded to 64 B.

| Function | Command | Format | Notes |
|---|---|---|---|
| DPI (presets) | `0x2C` | `<count> <active> <x1> <y1> ...` | `truemove_air` table (DPI→byte, ~dpi/43.1), `xxyy` layout (5 X slots then 5 Y slots), 1–5 presets, 100–18000 DPI, step 100 |
| Polling rate | `0x17` | `0x00`=1000 Hz, `0x01`=500, `0x02`=250, `0x03`=125 | |
| Button mapping | `0x19` | 6 fields × 5 B, offsets 0x00/0x05/0x0A/0x0F/0x14/0x19 | `0x00`=disable, `0x01–0x05`=button N, `0x30`=DPI switch, `0x31`/`0x32`=scroll, `0x51`=keyboard key (USB HID usage), `0x61`=media key |
| Battery (read) | `0xAA 0x01` | response: `[level, ?, charging]` | **verified on our hardware: `3b 00 00` → 59%, not charging** |
| Save to flash | `0x09` | — | without it, settings are live-only and lost on replug |
| Event: CPI switch | iface 2 (`0xFF00`) | `0xAD <count> <active> <wire...>` | push on every physical DPI-button press (documented for the wired Gen 2) |

Missing features (rivalcfg doesn't support them yet; known from the wired
Gen 2 via alloyctl): zone colors (`0x21` 3-zone mask + RGB, `0x22` rainbow,
`0x23` brightness `0x00–0x64`, `0x26` reactive, `0x27` power-up lighting),
firmware version (`0x90` — ASCII response).
**Note:** the wired Gen 2 uses different command bytes (0x34/0x2B/0x21/0x2A/0x11),
so the alloyctl map is a semantic guide, not drop-in bytes — it needs
verification against the wireless (e.g. by capturing GG traffic in a VM).

No read-back of settings; the device does not answer `0x10`/`0x12`/`0x92`.
Acceleration / angle-snap in SteelSeries GG is applied **host-side** (in
software), it is not a firmware command.

## Protocol: Arctis 7+ (1038:220E)

Source: HeadsetControl `lib/devices/steelseries_arctis_7_plus.hpp` +
`protocols/steelseries_protocol.hpp`. **64-byte output reports** on interface
3 (usage page `0xFFC0`), report ID `0x00`, payload zero-padded.

| Function | Command | Format | Notes |
|---|---|---|---|
| Status (battery/chatmix) | `00 B0` | response: `B0 <conn> <bat 0..4> <charging> <game 0..100> <chat 0..100>` | **verified: `b0 03 01 03 54 64`** → online (0x03), battery 1/4=25%, not charging, game 84%, chat 100% |
| Sidetone | `00 39 <0..3>` | 4 levels | each set is followed by save `00 09` |
| Inactive time | `00 A3 <minutes 0..90>` | | |
| EQ preset | `00 33 <10×band> 00` | 4 presets (flat/bass/smiley/focus) | |
| Custom EQ | `00 33 <10×band> 00` | band = `0x18 + 2×dB`, ±12 dB, 0.5 dB steps | |
| Audio settings read | `00 20` | 0x20 frame (beware: async 0xB0 frames can interleave) | |
| Save to flash | `00 09` | — | GG sends it after every setter; don't spam it (flash writes) |
| ChatMix (events) | iface 5 (`0xFF00`) | frames with game/chat values when the dial moves | verified by kpracuk.dev on real hardware |

Important: commands go via **`hid_write`** (output reports), NOT feature
reports — that was the trap in HeadsetControl discussion #203.

ChatMix as an *audio feature* (separate game/chat streams) only works with
**SteelSeries Sonar**, which creates virtual audio devices and mixes
host-side. The dial itself is a plain HID event — it can drive anything
(e.g. a menu bar app), but a full "Sonar for macOS" is a separate, large
project (CoreAudio HAL plugin / DriverKit audio).

---

## How GG talks to the devices (architecture)

- GG (Electron/CEF + a native core) ↔ device: **plain HID** — nothing more.
  There is no hidden network/bulk protocol for configuration.
- Everything "smart" (Sonar, accel/angle-snap, per-app audio) = host-side.
- Known traps: unnumbered reports (`0x00` prefix), 64 B zero-padded frames,
  async status frames interleaving with `0x20` responses, no read-back of
  the mouse configuration.

## Methodology for the missing features

1. **Capturing GG ↔ device traffic:**
   - macOS: Wireshark **cannot** capture USB (no usbmon). Instead:
     a Windows/Linux VM (UTM/Parallels) with USB passthrough + Wireshark
     (Windows is also limited → a **Linux VM with usbmon** or USBlyzer on
     Windows works best).
   - We already have `SteelSeriesGG125.0.0Setup.exe` in Downloads → use it
     inside the VM.
   - Alternative without a VM: **Frida hooks on the macOS GG** (hook
     `IOHIDDeviceSetReport` in the native core) — the macOS GG sends the
     same commands.
2. **Command replay** via hidapi (like flozz did for the Arctis 7):
   flip one option in GG → diff the packets → replay → confirm.
3. **Safety:** avoid spamming save (`0x09`/`0x11`) — it writes to flash.
   Read commands (battery/status) are safe. Have a recovery plan: factory
   reset via hardware buttons (mouse: hold both buttons while plugging in;
   headset: dongle pairing button).

## Project roadmap

- [x] Device and HID interface inventory (hidutil + hidapi)
- [x] PoC: battery/status reads for both devices (`poc/probe.py`)
- [ ] CLI for mouse settings (DPI, polling, buttons) — port of the rivalcfg protocol
- [ ] CLI for headset settings (sidetone, EQ, inactive time) — port from HeadsetControl
- [ ] Event listening: ChatMix dial (iface 5), DPI button (iface 2)
- [ ] RE of the missing bits: mouse colors/power (VM + Wireshark or Frida)
- [ ] Eventually: a menubar app / daemon (Swift + IOHIDManager or Rust + CoreFoundation)

## References

- rivalcfg (SteelSeries mice): https://github.com/flozz/rivalcfg
  - Rival 3 Wireless Gen 2 profile: `rivalcfg/devices/rival3_wireless_gen2.py`
- HeadsetControl (headsets): https://github.com/Sapd/HeadsetControl
  - `lib/devices/steelseries_arctis_7_plus.hpp`, `lib/devices/protocols/steelseries_protocol.hpp`
- alloyctl — Rival 3 Gen 2 (wired) protocol with hardware-verified commands:
  https://alloy.szymon-wilczek.me/protocol/steelseries-rival3-gen2.html
- Linux kernel `hid-steelseries-arctis.c` (status/battery of older Arctis):
  https://github.com/torvalds/linux/blob/master/drivers/hid/hid-steelseries-arctis.c
- dfanara/Arctis-on-Linux — chat mixer over HID: https://github.com/dfanara/arctis-on-linux
- flozz' blog: RE of the Arctis 7 (VM + Wireshark + replay methodology):
  https://blog.flozz.fr/2020/05/25/reverse-engineering-recuperer-le-niveau-de-batterie-du-casque-sans-fil-steelseries-arctis-7/
- kpracuk.dev — reading ChatMix over HID (Rust + hidapi): https://kpracuk.dev/articles/reading-hid-data-from-arctis-7-headphones/
- HeadsetControl discussion #203 — the write vs feature-report trap: https://github.com/Sapd/HeadsetControl/discussions/203
