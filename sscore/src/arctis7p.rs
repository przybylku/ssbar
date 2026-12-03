//! SteelSeries Arctis 7+ (1038:220E, also 0x2212 PS5 / 0x2216 Xbox / 0x2236
//! Destiny variants).
//!
//! All traffic goes through HID interface 3 (usage page 0xFFC0) as unnumbered
//! 64-byte output reports. Ported from HeadsetControl's C++ implementation
//! (lib/devices/steelseries_arctis_7_plus.hpp + protocols/steelseries_protocol.hpp):
//!
//!   status      0xB0          -> [B0, conn, bat 0..4, charging, game, chat]
//!   sidetone    0x39 <0..3>   (+ save)
//!   inactive    0xA3 <minutes> (+ save)
//!   equalizer   0x33 <10 bands> 0x00   (+ save), band = 0x18 + 2*dB
//!   save        0x09
//!
//! ChatMix dial events stream on interface 5 (usage page 0xFF00): frame
//! layout [?, game, chat] (verified by kpracuk.dev on real hardware).

use hidapi::HidDevice;

use crate::hid;

pub const PID: u16 = 0x220e;
pub const PIDS: [u16; 4] = [0x220e, 0x2212, 0x2216, 0x2236];
pub const EVENT_IFACE: i32 = 5;

pub const EQ_BASIS: u8 = 0x18; // 0 dB
pub const EQ_BANDS: usize = 10;

#[derive(Debug, Clone, Copy)]
pub struct Status {
    pub online: bool,
    pub battery_level: u8, // 0..4
    pub charging: bool,
    pub game_volume: u8, // 0..100
    pub chat_volume: u8, // 0..100
}

impl Status {
    pub fn battery_percent(&self) -> u8 {
        (self.battery_level * 25).min(100)
    }
}

/// Read the status frame from the dongle (works even when the headset is off).
pub fn status(dev: &HidDevice) -> Result<Status, String> {
    hid::write(dev, &[0xB0])?;
    let buf = hid::read_expect(dev, 0xB0, 128, 3)?;
    if buf.len() < 6 {
        return Err("short status response".into());
    }
    Ok(Status {
        online: buf[1] != 0x01,
        battery_level: buf[2],
        charging: buf[3] == 0x01,
        game_volume: buf[4],
        chat_volume: buf[5],
    })
}

/// Sidetone level 0..3. Auto-saved to the headset (single save after the set).
pub fn set_sidetone(dev: &HidDevice, level: u8, persist: bool) -> Result<(), String> {
    if level > 3 {
        return Err("sidetone level must be 0-3".into());
    }
    hid::write(dev, &[0x39, level])?;
    settle(dev);
    if persist {
        save(dev)
    } else {
        Ok(())
    }
}

/// Auto-sleep after N minutes of inactivity (0-90). Auto-saved.
pub fn set_inactive(dev: &HidDevice, minutes: u8, persist: bool) -> Result<(), String> {
    if minutes > 90 {
        return Err("inactive time must be 0-90 minutes".into());
    }
    hid::write(dev, &[0xA3, minutes])?;
    settle(dev);
    if persist {
        save(dev)
    } else {
        Ok(())
    }
}

pub type EqBands = [u8; EQ_BANDS];

pub const EQ_PRESET_FLAT: EqBands = [0x18; EQ_BANDS];
pub const EQ_PRESET_BASS: EqBands = [0x1f, 0x20, 0x1a, 0x15, 0x15, 0x16, 0x16, 0x16, 0x16, 0x23];
pub const EQ_PRESET_SMILE: EqBands = [0x1e, 0x1b, 0x15, 0x10, 0x10, 0x13, 0x1b, 0x1e, 0x20, 0x1f];
pub const EQ_PRESET_FOCUS: EqBands = [0x0e, 0x16, 0x11, 0x13, 0x20, 0x24, 0x1f, 0x11, 0x18, 0x11];

/// Write a full 10-band EQ (raw wire bytes). Auto-saved.
///
/// The Arctis DSP glitches if reports land back-to-back while audio is
/// streaming, so we give the device a moment after the EQ write and drain any
/// pending input frames before saving to flash.
pub fn set_eq(dev: &HidDevice, bands: &EqBands, persist: bool) -> Result<(), String> {
    let mut payload = [0u8; EQ_BANDS + 2];
    payload[0] = 0x33;
    payload[1..1 + EQ_BANDS].copy_from_slice(bands);
    payload[EQ_BANDS + 1] = 0x00;
    hid::write(dev, &payload)?;
    settle(dev);
    if persist {
        save(dev)
    } else {
        Ok(())
    }
}

/// Brief pause + input-queue drain after a write, before the next report.
fn settle(dev: &HidDevice) {
    std::thread::sleep(std::time::Duration::from_millis(180));
    hid::drain_input(dev);
}

/// Convert 10 band gains (in dB, step 0.5, range -12..+12) to wire bytes.
pub fn eq_wire_from_db(values: &[f32; EQ_BANDS]) -> Result<EqBands, String> {
    let mut out = [0u8; EQ_BANDS];
    for (i, v) in values.iter().enumerate() {
        if !(-12.0..=12.0).contains(v) {
            return Err(format!("band {} out of range: {v} dB (allowed -12..+12)", i + 1));
        }
        let v = (v * 2.0).round() / 2.0; // snap to 0.5 dB steps
        out[i] = EQ_BASIS.wrapping_add((v * 2.0) as i8 as u8);
    }
    Ok(out)
}

/// Commit current live settings to the headset's flash.
pub fn save(dev: &HidDevice) -> Result<(), String> {
    hid::write(dev, &[0x09])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn eq_wire_encoding() {
        let flat = [0.0; 10];
        assert_eq!(eq_wire_from_db(&flat).unwrap(), EQ_PRESET_FLAT);
        let boosted = [12.0; 10];
        assert_eq!(eq_wire_from_db(&boosted).unwrap()[0], 0x30);
        let cut = [-12.0; 10];
        assert_eq!(eq_wire_from_db(&cut).unwrap()[0], 0x00);
        // HeadSetControl's "Bass Boost" preset is +3.5,+4,+1,-1.5,-1.5,-1,-1,-1,-1,+5.5 dB
        let bass = [3.5, 4.0, 1.0, -1.5, -1.5, -1.0, -1.0, -1.0, -1.0, 5.5];
        assert_eq!(eq_wire_from_db(&bass).unwrap(), EQ_PRESET_BASS);
        assert!(eq_wire_from_db(&[13.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]).is_err());
    }
}
