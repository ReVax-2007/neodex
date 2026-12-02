//! Network status: primary interface, IPv4, throughput and latency.
//! Latency is a TCP connect to 1.1.1.1:443; ICMP ping would need root.

use std::net::{IpAddr, SocketAddr, TcpStream};
use std::time::{Duration, Instant};

use serde::Serialize;
use sysinfo::Networks;
use tauri::{AppHandle, Emitter};

const INTERVAL: Duration = Duration::from_secs(2);
const PING_TARGET: ([u8; 4], u16) = ([1, 1, 1, 1], 443);

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct NetSnapshot {
    online: bool,
    interface: Option<String>,
    ipv4: Option<String>,
    ping_ms: Option<f64>,
    rx_per_sec: f64,
    tx_per_sec: f64,
    rx_total: u64,
    tx_total: u64,
    public_ip: Option<String>,
    dns: Vec<String>,
}

/// Public IP as Cloudflare sees it (same provider as the ping target).
fn public_ip() -> Option<String> {
    let mut res = crate::http::agent()
        .get("https://cloudflare.com/cdn-cgi/trace")
        .call()
        .ok()?;
    let body = res.body_mut().read_to_string().ok()?;
    body.lines()
        .find_map(|l| l.strip_prefix("ip="))
        .map(str::to_string)
}

/// Nameservers of the primary resolver, as macOS actually uses them (`scutil --dns`).
fn dns_servers() -> Vec<String> {
    let Ok(out) = std::process::Command::new("scutil").arg("--dns").output() else {
        return vec![];
    };
    let text = String::from_utf8_lossy(&out.stdout);
    let mut servers = Vec::new();
    // First "resolver #1" block is the default resolver.
    for line in text
        .lines()
        .skip_while(|l| !l.trim_start().starts_with("resolver #1"))
        .skip(1)
    {
        let l = line.trim();
        if l.starts_with("resolver #") || l.starts_with("DNS configuration") {
            break;
        }
        if let Some((k, v)) = l.split_once(':') {
            if k.trim().starts_with("nameserver[") && !servers.contains(&v.trim().to_string()) {
                servers.push(v.trim().to_string());
            }
        }
    }
    servers
}

fn ping() -> Option<f64> {
    let addr = SocketAddr::from(PING_TARGET);
    let start = Instant::now();
    TcpStream::connect_timeout(&addr, Duration::from_secs(2)).ok()?;
    Some(start.elapsed().as_secs_f64() * 1000.0)
}

pub fn spawn_sampler(app: AppHandle) {
    std::thread::Builder::new()
        .name("net".into())
        .spawn(move || {
            let Ok(mut nets) = Networks::new_with_refreshed_list() else {
                return;
            };
            let mut tick = 0u32;
            let mut last_ping = None;
            let mut public = None;
            let mut dns = Vec::new();
            let mut last_local: Option<String> = None;
            let mut last_refresh = Instant::now();
            loop {
                std::thread::sleep(INTERVAL);
                nets.refresh(true);
                // Byte counts are since the previous refresh, which can be well over INTERVAL
                // ago when a ping or public-IP lookup was slow (offline, network change).
                let secs = last_refresh.elapsed().as_secs_f64().max(0.001);
                last_refresh = Instant::now();

                // Primary interface: the busiest one that has a non-loopback IPv4 address.
                let primary = nets
                    .iter()
                    .filter_map(|(name, data)| {
                        let v4 = data.ip_networks().iter().find_map(|n| match n.addr {
                            IpAddr::V4(a) if !a.is_loopback() && !a.is_link_local() => Some(a),
                            _ => None,
                        })?;
                        Some((name, data, v4))
                    })
                    .max_by_key(|(_, d, _)| d.total_received() + d.total_transmitted());

                if tick % 3 == 0 {
                    last_ping = ping();
                }
                if tick % 15 == 0 {
                    dns = dns_servers();
                }
                // Public IP: every 5 minutes, right away when the local network changes, and
                // every 30 s while it's unknown but the network is up (e.g. started offline).
                let local = primary.map(|(n, _, a)| format!("{}/{a}", n.to_string_lossy()));
                let retry = public.is_none() && last_ping.is_some() && tick % 15 == 0;
                if tick % 150 == 0 || local != last_local || retry {
                    public = if last_ping.is_some() || tick == 0 {
                        public_ip()
                    } else {
                        None
                    };
                    last_local = local;
                }
                tick = tick.wrapping_add(1);

                let snap = NetSnapshot {
                    online: last_ping.is_some(),
                    interface: primary.map(|(n, _, _)| n.to_string_lossy().into_owned()),
                    ipv4: primary.map(|(_, _, a)| a.to_string()),
                    ping_ms: last_ping,
                    rx_per_sec: primary
                        .map(|(_, d, _)| d.received() as f64 / secs)
                        .unwrap_or(0.0),
                    tx_per_sec: primary
                        .map(|(_, d, _)| d.transmitted() as f64 / secs)
                        .unwrap_or(0.0),
                    rx_total: primary.map(|(_, d, _)| d.total_received()).unwrap_or(0),
                    tx_total: primary.map(|(_, d, _)| d.total_transmitted()).unwrap_or(0),
                    public_ip: public.clone(),
                    dns: dns.clone(),
                };
                let _ = app.emit("net", snap);
            }
        })
        .expect("failed to start net thread");
}
