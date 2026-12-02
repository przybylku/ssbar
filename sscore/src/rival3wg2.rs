//! SteelSeries Rival 3 Wireless Gen 2 (1038:1872), 2.4 GHz mode.
//!
//! All traffic goes through HID interface 3 as unnumbered 64-byte output
//! reports. Command set ported from rivalcfg's device profile
//! (rivalcfg/devices/rival3_wireless_gen2.py):
//!
//!   battery   0xAA 0x01      -> response [level, ?, charging]
//!   dpi       0x2C count active x1..x5 y1..y5   (xxyy layout, 5 slots per axis)
//!   polling   0x17 <rate>
//!   save      0x09
//!
//! Unsolicited events (DPI-button presses) stream on interface 2 (usage page
//! 0xFF00), known frame: 0xAD <count> <active> <wire bytes...>.

use hidapi::HidDevice;

use crate::dpi_table::{self, Preset};
use crate::hid;

pub const PID: u16 = 0x1872;
pub const EVENT_IFACE: i32 = 2;

/// Query the battery. Returns (percent, charging).
pub fn battery(dev: &HidDevice) -> Result<(u8, bool), String> {
    hid::write(dev, &[0xAA, 0x01])?;
    let mut buf = [0u8; 64];
    let n = dev
        .read_timeout(&mut buf, 1000)
        .map_err(|e| format!("HID read failed: {e}"))?;
    if n < 3 {
        return Err("timeout: no battery response from mouse".into());
    }
    Ok((buf[0], buf[2] != 0))
}

/// Set DPI presets (live only — persist with [`save`]).
/// The active preset always resets to the first one (device behavior).
pub fn set_dpi(dev: &HidDevice, presets: &[Preset]) -> Result<(), String> {
    let mut payload = [0u8; 14];
    payload[0] = 0x2C;
    payload[1] = presets.len() as u8;
    payload[2] = 1; // active preset: 1-based, first
    for (i, p) in presets.iter().enumerate() {
        payload[3 + i] = dpi_table::encode(p.x); // x1..x5
        payload[8 + i] = dpi_table::encode(p.y); // y1..y5
    }
    hid::write(dev, &payload)
}

/// Set the polling rate in Hz.
pub fn set_polling(dev: &HidDevice, rate: u16) -> Result<(), String> {
    let byte = match rate {
        1000 => 0x00,
        500 => 0x01,
        250 => 0x02,
        125 => 0x03,
        other => return Err(format!("unsupported polling rate {other} (use 125/250/500/1000)")),
    };
    hid::write(dev, &[0x17, byte])
}

/// Commit live settings to the mouse's onboard flash.
pub fn save(dev: &HidDevice) -> Result<(), String> {
    hid::write(dev, &[0x09])
}
