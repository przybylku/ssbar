#!/usr/bin/env python3
"""
Proof of Concept: talking to SteelSeries devices on macOS via HID (user-space).

Devices:
  - Rival 3 Wireless Gen 2 mouse  (VID 0x1038, PID 0x1872) — config on interface 3
  - Arctis 7+ headset dongle      (VID 0x1038, PID 0x220E) — control on interface 3 (usage page 0xFFC0)

Only READ-ONLY commands are sent (battery / status). No save, no config writes.

Protocol sources:
  - rivalcfg: https://github.com/flozz/rivalcfg  (rivalcfg/devices/rival3_wireless_gen2.py)
  - HeadsetControl: https://github.com/Sapd/HeadsetControl
    (lib/devices/steelseries_arctis_7_plus.hpp + protocols/steelseries_protocol.hpp)
"""

import hid
import sys

STEELSERIES_VID = 0x1038
RIVAL3_WG2_PID = 0x1872
ARCTIS_7P_PID = 0x220E

REPORT_SIZE = 64


def enumerate_devices():
    print("=== SteelSeries HID interfaces ===")
    for dev in hid.enumerate(STEELSERIES_VID):
        pid = dev["product_id"]
        iface = dev["interface_number"]
        usage_page = dev["usage_page"]
        marker = ""
        if pid == RIVAL3_WG2_PID and iface == 3:
            marker = "  <-- mouse config"
        elif pid == ARCTIS_7P_PID and usage_page == 0xFFC0:
            marker = "  <-- headset control"
        print(f"  PID=0x{pid:04x} iface={iface} usage_page=0x{usage_page:04x} "
              f"usage=0x{dev['usage']:04x} path={dev['path']!r}{marker}")


def open_by(vid, pid, iface=None, usage_page=None):
    for dev in hid.enumerate(vid, pid):
        if iface is not None and dev["interface_number"] != iface:
            continue
        if usage_page is not None and dev["usage_page"] != usage_page:
            continue
        h = hid.device()
        h.open_path(dev["path"])
        return h
    return None


def rx(h, size=REPORT_SIZE, timeout_ms=1500):
    """Read one HID input report and return it as bytes (or None on timeout)."""
    data = h.read(size, timeout_ms)
    return bytes(data) if data else None


def probe_mouse():
    print("\n=== Rival 3 Wireless Gen 2 (battery query 0xAA 0x01, iface 3) ===")
    h = open_by(STEELSERIES_VID, RIVAL3_WG2_PID, iface=3)
    if h is None:
        print("  !! could not open interface 3")
        return
    try:
        # rivalcfg: battery query = output report [0xAA, 0x01] (64B zero-padded)
        # hidapi: first byte is the report ID -> 0x00 for unnumbered reports
        report = bytes([0x00, 0xAA, 0x01]) + bytes(REPORT_SIZE - 3)
        h.write(report)
        for i in range(3):
            resp = rx(h)
            if resp is None:
                print(f"  read {i}: (timeout)")
                continue
            print(f"  read {i}: {resp[:8].hex(' ')} ...")
            # observed on macOS: response is [level, ?, charging] with no echo
            # (rivalcfg: level=data[0], is_charging=data[2])
            if len(resp) >= 3:
                level = resp[0]
                charging = bool(resp[2])
                print(f"  => battery: {level}%  charging={charging}")
                break
    finally:
        h.close()


def probe_headset():
    print("\n=== Arctis 7+ (status query 0x00 0xB0, iface 3 / usage page 0xFFC0) ===")
    h = open_by(STEELSERIES_VID, ARCTIS_7P_PID, usage_page=0xFFC0)
    if h is None:
        print("  !! could not open 0xFFC0 usage-page interface")
        return
    try:
        # HeadsetControl: readDeviceStatus = write [0x00, 0xB0], read >= 4 bytes
        report = bytes([0x00, 0xB0]) + bytes(REPORT_SIZE - 2)
        h.write(report)
        for i in range(3):
            resp = rx(h, size=128)
            if resp is None:
                print(f"  read {i}: (timeout)")
                continue
            print(f"  read {i}: {resp[:16].hex(' ')} ...")
            # observed frame: B0 <conn> <battery 0..4> <charging?> <game> <chat>
            # conn=0x03 connected / 0x01 offline; charging flag == 0x01 when charging
            data = resp
            if len(data) >= 6:
                offline = data[1] == 0x01
                battery_raw = data[2]           # 0..4
                charging = data[3] == 0x01
                game_vol = data[4]               # 0..100
                chat_vol = data[5]                # 0..100
                level = min(100, battery_raw * 25)  # HeadsetControl: map(0..4 -> 0..100)
                print(f"  => offline={offline} battery={level}% (raw {battery_raw}/4) "
                      f"charging={charging} game={game_vol} chat={chat_vol}")
                break
    finally:
        h.close()


if __name__ == "__main__":
    enumerate_devices()
    probe_mouse()
    probe_headset()
    print("\nDone.")
