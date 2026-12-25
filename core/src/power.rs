//! Battery and power details (macOS), read from the IORegistry with `ioreg`: charge,
//! time left, health, cycles, temperature, power in or out, the adapter, Low Power Mode,
//! and the batteries of connected Bluetooth mice, keyboards and trackpads.

use std::collections::HashMap;
use std::process::Command;

use serde::Serialize;

#[derive(Clone, Serialize, Default, PartialEq, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Power {
    /// Internal battery, if there is one.
    pub battery: Option<Battery>,
    pub low_power_mode: bool,
    /// Wireless accessories that report a charge level.
    pub devices: Vec<Device>,
}

#[derive(Clone, Serialize, PartialEq, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Battery {
    pub percent: u8,
    /// "charging", "charged" (full on power), "ac" (on power, not charging), "battery".
    pub state: &'static str,
    /// Minutes to full while charging, to empty on battery; None while macOS is still estimating.
    pub minutes: Option<u32>,
    /// Full-charge capacity as a share of the design capacity.
    pub health_pct: Option<f32>,
    pub capacity_mah: Option<u32>,
    pub design_mah: Option<u32>,
    pub cycles: Option<u32>,
    pub temp_c: Option<f32>,
    /// Power into (+) or out of (−) the battery.
    pub watts: Option<f32>,
    pub adapter_watts: Option<u32>,
}

#[derive(Clone, Serialize, PartialEq, Debug)]
pub struct Device {
    pub name: String,
    pub percent: u8,
}

fn run(cmd: &str, args: &[&str]) -> Option<String> {
    let out = Command::new(cmd).args(args).output().ok()?;
    out.status
        .success()
        .then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

/// Spawns `ioreg` twice and `pmset` once: call every few seconds, not in a tight loop.
pub fn read() -> Power {
    Power {
        battery: run("/usr/sbin/ioreg", &["-rn", "AppleSmartBattery"])
            .and_then(|t| parse_battery(&t)),
        low_power_mode: run("/usr/bin/pmset", &["-g"]).is_some_and(|t| {
            t.lines()
                .any(|l| l.split_whitespace().eq(["lowpowermode", "1"]))
        }),
        devices: run("/usr/sbin/ioreg", &["-r", "-k", "BatteryPercent", "-l"])
            .map(|t| parse_devices(&t))
            .unwrap_or_default(),
    }
}

/// Top-level `"Key" = value` lines of an ioreg entry.
fn fields(text: &str) -> HashMap<&str, &str> {
    let mut map = HashMap::new();
    for line in text.lines() {
        let line = line.trim_start_matches([' ', '|', '\t']);
        let Some(rest) = line.strip_prefix('"') else {
            continue;
        };
        let Some((key, value)) = rest.split_once("\" = ") else {
            continue;
        };
        map.entry(key).or_insert(value.trim());
    }
    map
}

/// `"Key"=123` inside an inline dictionary such as `"AdapterDetails" = {…}`.
fn inline_num(dict: &str, key: &str) -> Option<u64> {
    let at = dict.find(&format!("\"{key}\"="))? + key.len() + 3;
    let digits: String = dict[at..]
        .chars()
        .take_while(char::is_ascii_digit)
        .collect();
    digits.parse().ok()
}

fn parse_battery(text: &str) -> Option<Battery> {
    let f = fields(text);
    let num = |k: &str| f.get(k).and_then(|v| v.parse::<u64>().ok());
    let yes = |k: &str| f.get(k) == Some(&"Yes");
    if f.get("BatteryInstalled").is_some_and(|v| *v == "No") {
        return None;
    }
    // On Apple silicon CurrentCapacity/MaxCapacity are already percentages; on Intel, mAh.
    let percent = (num("CurrentCapacity")? as f64 / num("MaxCapacity")?.max(1) as f64 * 100.0)
        .round()
        .min(100.0) as u8;
    let external = yes("ExternalConnected");
    let state = match (yes("IsCharging"), external, yes("FullyCharged")) {
        (true, ..) => "charging",
        (false, true, true) => "charged",
        (false, true, false) => "ac",
        (false, false, _) => "battery",
    };
    // 65535 means "still estimating".
    let minutes = |k: &str| num(k).filter(|m| *m < 65535).map(|m| m as u32);
    let minutes = match state {
        "charging" => minutes("AvgTimeToFull").or_else(|| minutes("TimeRemaining")),
        "battery" => minutes("AvgTimeToEmpty").or_else(|| minutes("TimeRemaining")),
        _ => None,
    };
    // macOS 27 moved these into the "BatteryData" dictionary, printed on one line.
    let cap = |k: &str| num(k).or_else(|| inline_num(text, k));
    let capacity = cap("AppleRawMaxCapacity").or_else(|| cap("NominalChargeCapacity"));
    let design = cap("DesignCapacity");
    let health = match (capacity, design) {
        (Some(c), Some(d)) if d > 0 => Some((c as f32 / d as f32 * 100.0).min(100.0)),
        _ => None,
    };
    // Amperage is a signed mA value printed as an unsigned 64-bit number.
    let amps = num("InstantAmperage")
        .or_else(|| num("Amperage"))
        .map(|a| a as i64 as f32 / 1000.0);
    let volts = num("Voltage").map(|v| v as f32 / 1000.0);
    let watts = match (volts, amps) {
        (Some(v), Some(a)) => Some(v * a),
        _ => None,
    };
    let adapter_watts = f
        .get("AdapterDetails")
        .filter(|_| external)
        .and_then(|d| inline_num(d, "Watts"))
        .map(|w| w as u32);
    Some(Battery {
        percent,
        state,
        minutes,
        health_pct: health,
        capacity_mah: capacity.map(|c| c as u32),
        design_mah: design.map(|d| d as u32),
        cycles: num("CycleCount").map(|c| c as u32),
        // Hundredths of a degree Celsius.
        temp_c: num("Temperature").map(|t| t as f32 / 100.0),
        watts,
        adapter_watts,
    })
}

/// Each `+-o` entry with a "BatteryPercent": its "Product" name and percent.
fn parse_devices(text: &str) -> Vec<Device> {
    let mut out = Vec::new();
    for entry in text.split("+-o ").skip(1) {
        let f = fields(entry);
        let Some(percent) = f.get("BatteryPercent").and_then(|v| v.parse::<u8>().ok()) else {
            continue;
        };
        let name = f
            .get("Product")
            .map(|p| p.trim_matches('"').to_string())
            .unwrap_or_else(|| "Accessory".into());
        if !out.iter().any(|d: &Device| d.name == name) {
            out.push(Device {
                name,
                percent: percent.min(100),
            });
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const CHARGING: &str = r#"+-o AppleSmartBattery  <class AppleSmartBattery>
    {
      "CurrentCapacity" = 81
      "TimeRemaining" = 57
      "Amperage" = 2811
      "AvgTimeToFull" = 57
      "ExternalConnected" = Yes
      "NominalChargeCapacity" = 6291
      "FullyCharged" = No
      "MaxCapacity" = 100
      "InstantAmperage" = 2811
      "Temperature" = 3034
      "AvgTimeToEmpty" = 65535
      "IsCharging" = Yes
      "DesignCapacity" = 6249
      "Voltage" = 12829
      "CycleCount" = 34
      "AppleRawMaxCapacity" = 6139
      "AdapterDetails" = {"IsWireless"=No,"AdapterVoltage"=20000,"Watts"=100,"Current"=4990}
    }"#;

    #[test]
    fn charging_battery() {
        let b = parse_battery(CHARGING).unwrap();
        assert_eq!(
            (b.percent, b.state, b.minutes, b.cycles),
            (81, "charging", Some(57), Some(34))
        );
        assert_eq!(
            (b.capacity_mah, b.design_mah, b.adapter_watts),
            (Some(6139), Some(6249), Some(100))
        );
        assert!((b.health_pct.unwrap() - 98.24).abs() < 0.1);
        assert!((b.temp_c.unwrap() - 30.34).abs() < 0.01);
        assert!((b.watts.unwrap() - 36.06).abs() < 0.1);
    }

    #[test]
    fn discharging_battery() {
        let text = CHARGING
            .replace("\"IsCharging\" = Yes", "\"IsCharging\" = No")
            .replace("\"ExternalConnected\" = Yes", "\"ExternalConnected\" = No")
            .replace(
                "\"InstantAmperage\" = 2811",
                "\"InstantAmperage\" = 18446744073709550616",
            ) // -1000 mA
            .replace("\"AvgTimeToEmpty\" = 65535", "\"AvgTimeToEmpty\" = 312");
        let b = parse_battery(&text).unwrap();
        assert_eq!(
            (b.state, b.minutes, b.adapter_watts),
            ("battery", Some(312), None)
        );
        assert!((b.watts.unwrap() + 12.83).abs() < 0.1);
    }

    #[test]
    fn devices() {
        let text = r#"+-o AppleDeviceManagementHIDEventService  <class …>
    {
      "Product" = "Magic Mouse"
      "BatteryPercent" = 57
    }
+-o AppleDeviceManagementHIDEventService  <class …>
    {
      "Product" = "Magic Keyboard"
      "BatteryPercent" = 100
    }
+-o Something  <class …>
    {
      "Product" = "Magic Mouse"
      "BatteryPercent" = 57
    }"#;
        assert_eq!(
            parse_devices(text),
            vec![
                Device {
                    name: "Magic Mouse".into(),
                    percent: 57
                },
                Device {
                    name: "Magic Keyboard".into(),
                    percent: 100
                }
            ]
        );
    }
}

#[cfg(test)]
mod live {
    /// `cargo test --lib power::live -- --ignored --nocapture` prints this Mac's readings.
    #[test]
    #[ignore]
    fn this_mac() {
        println!("{:#?}", super::read());
    }
}
