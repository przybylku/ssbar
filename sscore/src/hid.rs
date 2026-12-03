//! Low-level HID plumbing shared by all devices.
//!
//! SteelSeries devices use unnumbered 64-byte HID output reports: the first
//! byte of the report is the report ID (0x00), followed by the payload,
//! zero-padded to 64 bytes. Reads return raw frames without a report-ID prefix
//! (verified empirically on macOS).

use hidapi::{HidApi, HidDevice};
use std::os::unix::io::AsRawFd;

pub const VENDOR_STEELSERIES: u16 = 0x1038;

/// USB interface that carries configuration traffic on both supported devices.
pub const CONFIG_IFACE: i32 = 3;

pub struct HidCtx {
    api: HidApi,
}

impl HidCtx {
    pub fn new() -> Result<Self, hidapi::HidError> {
        Ok(Self { api: HidApi::new()? })
    }

    /// Open the config interface (iface 3) of the device with the given PID.
    pub fn open_config(&mut self, pid: u16) -> Result<HidDevice, String> {
        self.open(pid, CONFIG_IFACE)
    }

    /// Open the vendor event interface (usage page 0xFF00).
    pub fn open_events(&mut self, pid: u16, iface: i32) -> Result<HidDevice, String> {
        let _ = self.api.refresh_devices();
        let di = self
            .api
            .device_list()
            .find(|d| {
                d.vendor_id() == VENDOR_STEELSERIES
                    && d.product_id() == pid
                    && d.interface_number() == iface
                    && d.usage_page() == 0xFF00
            })
            .ok_or("event interface not found")?;
        di.open_device(&self.api).map_err(|e| e.to_string())
    }

    fn open(&mut self, pid: u16, iface: i32) -> Result<HidDevice, String> {
        let _ = self.api.refresh_devices();
        let di = self
            .api
            .device_list()
            .find(|d| {
                d.vendor_id() == VENDOR_STEELSERIES
                    && d.product_id() == pid
                    && d.interface_number() == iface
            })
            .ok_or_else(|| format!("device 1038:{pid:04x} not found (is it plugged in?)"))?;
        di.open_device(&self.api).map_err(|e| e.to_string())
    }
}

/// Build a 64-byte unnumbered output report from a payload.
pub fn report(payload: &[u8]) -> Vec<u8> {
    let mut r = vec![0u8; 64];
    r[0] = 0x00; // report ID for unnumbered reports
    let n = payload.len().min(63);
    r[1..1 + n].copy_from_slice(&payload[..n]);
    r
}

/// Send an output report.
pub fn write(dev: &HidDevice, payload: &[u8]) -> Result<(), String> {
    let r = report(payload);
    let n = dev.write(&r).map_err(|e| format!("HID write failed: {e}"))?;
    if n == 0 {
        return Err("HID write returned 0 bytes".into());
    }
    Ok(())
}

/// Read one input report, retrying a few times while skipping frames that do
/// not start with `expect` (async 0xB0 status frames can interleave).
pub fn read_expect(dev: &HidDevice, expect: u8, size: usize, tries: usize) -> Result<Vec<u8>, String> {
    let mut buf = vec![0u8; size];
    for _ in 0..tries {
        let n = dev
            .read_timeout(&mut buf, 1000)
            .map_err(|e| format!("HID read failed: {e}"))?;
        if n > 0 && buf[0] == expect {
            return Ok(buf[..n].to_vec());
        }
        if n == 0 {
            return Err("timeout: no response from device".into());
        }
    }
    Err("unexpected HID response".into())
}

/// Drop any pending unread input frames so later reads never see stale data.
pub fn drain_input(dev: &HidDevice) {
    let mut buf = [0u8; 128];
    // short non-blocking reads until the queue runs dry
    while dev.read_timeout(&mut buf, 10).map(|n| n > 0).unwrap_or(false) {}
}

// ---------- cross-process device lock ----------

/// SteelSeries dongles misbehave when several processes talk to them at once
/// (audio dropouts, overlapping frames). Serialize every sscore invocation
/// with an advisory flock on a lock file in the temp directory.
pub fn acquire_device_lock() -> Result<DeviceLock, String> {
    let path = std::env::temp_dir().join("sscore.lock");
    let f = std::fs::File::create(&path).map_err(|e| e.to_string())?;
    let fd = f.as_raw_fd();
    for _ in 0..30 {
        let rc = unsafe { libc::flock(fd, libc::LOCK_EX | libc::LOCK_NB) };
        if rc == 0 {
            return Ok(DeviceLock { _file: f });
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    Err("timed out waiting for another sscore instance to release the device".into())
}

pub struct DeviceLock {
    _file: std::fs::File, // released on drop
}
