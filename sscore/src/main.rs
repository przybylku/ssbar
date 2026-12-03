//! sscore — SteelSeries device control core.
//!
//! Talks pure HID to a Rival 3 Wireless Gen 2 mouse and an Arctis 7+ headset,
//! no kernel driver and no SteelSeries GG required. Protocols were
//! reverse-engineered by the rivalcfg and HeadsetControl projects; this is a
//! Rust port with live-event streaming added.

mod arctis7p;
mod dpi_table;
mod hid;
mod rival3wg2;

use std::io::Write;
use std::process::ExitCode;

use clap::{Parser, Subcommand, ValueEnum};
use hidapi::HidDevice;
use serde::Serialize;

#[derive(Copy, Clone, PartialEq, Eq, ValueEnum)]
enum DeviceArg {
    Mouse,
    Headset,
}

#[derive(Copy, Clone, PartialEq, Eq, ValueEnum)]
enum EqPresetArg {
    Flat,
    Bass,
    Smile,
    Focus,
}

#[derive(Parser)]
#[command(
    name = "sscore",
    version,
    about = "Control SteelSeries devices (Rival 3 Wireless Gen 2, Arctis 7+) over plain HID"
)]
struct Cli {
    #[command(subcommand)]
    cmd: Cmd,
}

#[derive(Subcommand)]
enum Cmd {
    /// Print the status of all supported devices (battery, chatmix, ...)
    Status {
        /// Output JSON (consumed by GUI apps)
        #[arg(long)]
        json: bool,
    },
    /// Set DPI presets on the mouse, e.g. "800:800,1600:1600".
    /// Live only — persist afterwards with `save mouse`.
    Dpi { presets: String },
    /// Set the mouse polling rate in Hz (125/250/500/1000). Live only.
    Polling { rate: u16 },
    /// Set headset sidetone level 0-3 (live; add --save to persist)
    Sidetone {
        level: u8,
        /// Also save the setting to the headset's flash memory
        #[arg(long)]
        save: bool,
    },
    /// Set the headset 10-band equalizer (live; add --save to persist)
    Eq {
        /// Built-in preset
        #[arg(long, value_enum)]
        preset: Option<EqPresetArg>,
        /// Custom bands in dB, comma-separated, 10 values (-12..+12, step 0.5)
        #[arg(long)]
        custom: Option<String>,
        /// Also save the setting to the headset's flash memory
        #[arg(long)]
        save: bool,
    },
    /// Set headset auto-sleep after N inactive minutes, 0-90 (live; --save to persist)
    Inactive {
        minutes: u8,
        /// Also save the setting to the headset's flash memory
        #[arg(long)]
        save: bool,
    },
    /// Save live settings to the device's onboard memory (flash)
    Save { device: DeviceArg },
    /// Stream live events (chatmix dial, DPI button) as JSON lines
    Listen,
}

// ---------- status payload ----------

#[derive(Serialize)]
struct MouseJson {
    battery: u8,
    charging: bool,
}

#[derive(Serialize)]
struct HeadsetJson {
    online: bool,
    battery_level: u8,
    battery_percent: u8,
    charging: bool,
    game_volume: u8,
    chat_volume: u8,
}

#[derive(Serialize)]
struct StatusJson {
    #[serde(skip_serializing_if = "Option::is_none")]
    mouse: Option<MouseJson>,
    #[serde(skip_serializing_if = "Option::is_none")]
    headset: Option<HeadsetJson>,
}

fn main() -> std::process::ExitCode {
    let cli = Cli::parse();
    match run(&cli.cmd) {
        Ok(Some(msg)) => {
            println!("{msg}");
            ExitCode::SUCCESS
        }
        Ok(None) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::FAILURE
        }
    }
}

fn run(cmd: &Cmd) -> Result<Option<String>, String> {
    let mut ctx = hid::HidCtx::new().map_err(|e| format!("HID init failed: {e}"))?;

    // Serialize all device access across processes (the long-lived listener
    // reads a different interface and stays out of the lock).
    let _lock = if matches!(cmd, Cmd::Listen) {
        None
    } else {
        Some(hid::acquire_device_lock()?)
    };

    match cmd {
        Cmd::Status { json } => {
            let mouse = mouse_status_with_retry(&mut ctx);
            let headset = headset_status_with_retry(&mut ctx);

            if *json {
                let out = StatusJson { mouse, headset };
                println!("{}", serde_json::to_string_pretty(&out).unwrap());
            } else {
                print_human(&mouse, &headset);
            }
            Ok(None)
        }

        Cmd::Dpi { presets } => {
            let parsed = dpi_table::parse_presets(presets)?;
            let dev = open_mouse(&mut ctx)?;
            rival3wg2::set_dpi(&dev, &parsed)?;
            let list = parsed
                .iter()
                .map(|p| {
                    if p.x == p.y {
                        format!("{}", p.x)
                    } else {
                        format!("{}:{}", p.x, p.y)
                    }
                })
                .collect::<Vec<_>>()
                .join(", ");
            Ok(Some(format!(
                "DPI presets set (live): {list} — run `sscore save mouse` to persist"
            )))
        }

        Cmd::Polling { rate } => {
            let dev = open_mouse(&mut ctx)?;
            rival3wg2::set_polling(&dev, *rate)?;
            Ok(Some(format!("Polling rate set (live): {rate} Hz — run `sscore save mouse` to persist")))
        }

        Cmd::Sidetone { level, save } => {
            let dev = open_headset(&mut ctx)?;
            arctis7p::set_sidetone(&dev, *level, *save)?;
            Ok(Some(if *save {
                format!("Sidetone set to {level}/3 (saved to headset)")
            } else {
                format!("Sidetone set to {level}/3 (live only)")
            }))
        }

        Cmd::Eq { preset, custom, save } => {
            let dev = open_headset(&mut ctx)?;
            let bands = if let Some(p) = preset {
                match p {
                    EqPresetArg::Flat => arctis7p::EQ_PRESET_FLAT,
                    EqPresetArg::Bass => arctis7p::EQ_PRESET_BASS,
                    EqPresetArg::Smile => arctis7p::EQ_PRESET_SMILE,
                    EqPresetArg::Focus => arctis7p::EQ_PRESET_FOCUS,
                }
            } else if let Some(c) = custom {
                let values = parse_eq_custom(c)?;
                arctis7p::eq_wire_from_db(&values)?
            } else {
                return Err("specify --preset <flat|bass|smile|focus> or --custom \"v1,...,v10\"".into());
            };
            arctis7p::set_eq(&dev, &bands, *save)?;
            Ok(Some(if *save {
                "Equalizer set (saved to headset)".into()
            } else {
                "Equalizer set (live only)".into()
            }))
        }

        Cmd::Inactive { minutes, save } => {
            let dev = open_headset(&mut ctx)?;
            arctis7p::set_inactive(&dev, *minutes, *save)?;
            Ok(Some(format!(
                "Auto-sleep set to {minutes} min{}",
                if *save { " (saved to headset)" } else { " (live only)" }
            )))
        }

        Cmd::Save { device } => match device {
            DeviceArg::Mouse => {
                let dev = open_mouse(&mut ctx)?;
                rival3wg2::save(&dev)?;
                Ok(Some("Saved mouse settings to onboard memory".into()))
            }
            DeviceArg::Headset => {
                let dev = open_headset(&mut ctx)?;
                arctis7p::save(&dev)?;
                Ok(Some("Saved headset settings to onboard memory".into()))
            }
        },

        Cmd::Listen => listen(&mut ctx),
    }
}

// ---------- helpers ----------

/// Query the mouse with one retry — right after config writes (or when the
/// 2.4 GHz link idles) the dongle can be briefly unresponsive.
fn mouse_status_with_retry(ctx: &mut hid::HidCtx) -> Option<MouseJson> {
    for attempt in 0..2 {
        if let Ok(dev) = ctx.open_config(rival3wg2::PID) {
            if let Ok((battery, charging)) = rival3wg2::battery(&dev) {
                return Some(MouseJson { battery, charging });
            }
        }
        if attempt == 0 {
            std::thread::sleep(std::time::Duration::from_millis(400));
        }
    }
    None
}

fn headset_status_with_retry(ctx: &mut hid::HidCtx) -> Option<HeadsetJson> {
    for attempt in 0..2 {
        if let Ok(dev) = ctx.open_config(arctis7p::PID) {
            if let Ok(s) = arctis7p::status(&dev) {
                return Some(HeadsetJson {
                    online: s.online,
                    battery_level: s.battery_level,
                    battery_percent: s.battery_percent(),
                    charging: s.charging,
                    game_volume: s.game_volume,
                    chat_volume: s.chat_volume,
                });
            }
        }
        if attempt == 0 {
            std::thread::sleep(std::time::Duration::from_millis(400));
        }
    }
    None
}

fn open_mouse(ctx: &mut hid::HidCtx) -> Result<HidDevice, String> {
    ctx.open_config(rival3wg2::PID)
        .map_err(|_| "Rival 3 Wireless Gen 2 not found (2.4 GHz dongle plugged in?)".into())
}

fn open_headset(ctx: &mut hid::HidCtx) -> Result<HidDevice, String> {
    ctx.open_config(arctis7p::PID)
        .map_err(|_| "Arctis 7+ not found (dongle plugged in?)".into())
}

fn parse_eq_custom(s: &str) -> Result<[f32; 10], String> {
    let parts: Vec<&str> = s.split(',').map(|p| p.trim()).collect();
    if parts.len() != 10 {
        return Err(format!("expected 10 band values, got {}", parts.len()));
    }
    let mut out = [0f32; 10];
    for (i, p) in parts.iter().enumerate() {
        out[i] = p
            .parse::<f32>()
            .map_err(|_| format!("invalid band value: '{p}'"))?;
    }
    Ok(out)
}

fn print_human(mouse: &Option<MouseJson>, headset: &Option<HeadsetJson>) {
    if mouse.is_none() && headset.is_none() {
        println!("No SteelSeries devices found.");
        return;
    }
    if let Some(m) = mouse {
        println!("Rival 3 Wireless Gen 2 (mouse)");
        println!(
            "  battery:   {}%{}",
            m.battery,
            if m.charging { " (charging)" } else { "" }
        );
    }
    if let Some(h) = headset {
        println!("Arctis 7+ (headset)");
        let state = if !h.online {
            " [OFFLINE]"
        } else if h.charging {
            " (charging)"
        } else {
            ""
        };
        println!(
            "  battery:   ~{}% (level {}/4){}",
            h.battery_percent, h.battery_level, state
        );
        println!("  chatmix:   game {}% / chat {}%", h.game_volume, h.chat_volume);
    }
}

// ---------- live event streaming ----------

#[derive(Serialize)]
#[serde(tag = "type")]
enum Event {
    #[serde(rename = "chatmix")]
    Chatmix { game: u8, chat: u8 },
    #[serde(rename = "mouse_dpi")]
    MouseDpi { count: u8, active: u8 },
}

fn emit(e: &Event) {
    println!("{}", serde_json::to_string(e).unwrap());
    let _ = std::io::stdout().flush();
}

fn listen(ctx: &mut hid::HidCtx) -> Result<Option<String>, String> {
    eprintln!("listening for events (Ctrl-C to stop)...");
    let _ = std::io::stderr().flush();

    // Headset ChatMix dial on interface 5.
    if let Ok(dev) = ctx.open_events(arctis7p::PID, arctis7p::EVENT_IFACE) {
        std::thread::spawn(move || chatmix_loop(dev));
    }
    // Mouse DPI-button notifications on interface 2.
    if let Ok(dev) = ctx.open_events(rival3wg2::PID, rival3wg2::EVENT_IFACE) {
        std::thread::spawn(move || mouse_events_loop(dev));
    }

    loop {
        std::thread::park();
    }
}

fn chatmix_loop(dev: HidDevice) {
    let mut buf = [0u8; 8];
    loop {
        if let Ok(n) = dev.read(&mut buf) {
            if n >= 3 {
                emit(&Event::Chatmix {
                    game: buf[1],
                    chat: buf[2],
                });
            }
        }
    }
}

fn mouse_events_loop(dev: HidDevice) {
    let mut buf = [0u8; 64];
    loop {
        if let Ok(n) = dev.read(&mut buf) {
            if n < 3 {
                continue;
            }
            if buf[0] == 0xAD {
                // Active-CPI notification: AD <count> <active> <wire bytes...>
                emit(&Event::MouseDpi {
                    count: buf[1],
                    active: buf[2],
                });
            }
            // Other frames are ignored for now; dump nothing to keep the
            // JSON-lines stream clean.
        }
    }
}
