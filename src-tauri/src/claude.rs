//! Claude plan usage limits, from the same endpoint Claude Code's `/usage` uses.
//!
//! The OAuth token comes from Claude Code's Keychain item ("Claude Code-credentials")
//! via `/usr/bin/security`, so Keychain access is granted to that system tool once
//! instead of to every unsigned rebuild. The token is sent only to api.anthropic.com.
//! neoDEX never refreshes it: that would rotate Claude Code's refresh token and could
//! sign Claude Code out. An expired token waits for Claude Code to refresh it.
//!
//! Every limit in the response is forwarded, so new limit types appear without code changes.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::Serialize;
use serde_json::Value;
use std::sync::Mutex;

use tauri::{AppHandle, Emitter, Manager, State};

const USAGE_URL: &str = "https://api.anthropic.com/api/oauth/usage";
const BETA: &str = "oauth-2025-04-20";
const KEYCHAIN_SERVICE: &str = "Claude Code-credentials";
const FOCUSED_EVERY: Duration = Duration::from_secs(60);
const UNFOCUSED_EVERY: Duration = Duration::from_secs(180);

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct Limit {
    key: String,
    label: String,
    percent: f64,
    /// RFC 3339 timestamp, when the API gives one.
    resets_at: Option<String>,
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct ExtraUsage {
    enabled: bool,
    used_credits: Option<f64>,
    monthly_limit: Option<f64>,
    percent: Option<f64>,
}

#[derive(Clone, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct Usage {
    plan: Option<String>,
    limits: Vec<Limit>,
    extra: Option<ExtraUsage>,
    /// Milliseconds since the Unix epoch of the last successful fetch.
    updated_at: Option<u64>,
    error: Option<String>,
}

struct Credentials {
    token: String,
    plan: Option<String>,
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn read_credentials() -> Result<Credentials, String> {
    let out = std::process::Command::new("/usr/bin/security")
        .args(["find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"])
        .output()
        .map_err(|e| e.to_string())?;
    let raw = if out.status.success() {
        String::from_utf8_lossy(&out.stdout).into_owned()
    } else {
        // Non-macOS / older installs keep the same JSON in a file.
        let home = std::env::var("HOME").unwrap_or_default();
        std::fs::read_to_string(format!("{home}/.claude/.credentials.json")).map_err(|_| {
            "Not signed in to Claude Code (or Keychain access was denied)".to_string()
        })?
    };
    let v: Value = serde_json::from_str(raw.trim())
        .map_err(|_| "Unreadable Claude Code credentials".to_string())?;
    let oauth = &v["claudeAiOauth"];
    let token = oauth["accessToken"]
        .as_str()
        .ok_or("Claude Code is not signed in with a Claude account")?;
    Ok(Credentials {
        token: token.to_string(),
        plan: oauth["subscriptionType"].as_str().map(str::to_string),
    })
}

fn label_for(key: &str) -> String {
    match key {
        "five_hour" => "Current session (5h)".into(),
        "seven_day" => "Week · all models".into(),
        "seven_day_opus" => "Week · Opus".into(),
        "seven_day_sonnet" => "Week · Sonnet".into(),
        "seven_day_oauth_apps" => "Week · OAuth apps".into(),
        "seven_day_cowork" => "Week · Cowork".into(),
        other => {
            let rest = other
                .strip_prefix("seven_day_")
                .map(|r| format!("Week · {r}"));
            rest.unwrap_or_else(|| other.to_string()).replace('_', " ")
        }
    }
}

fn parse(body: &Value, plan: Option<String>) -> Usage {
    let mut limits = Vec::new();
    let mut extra = None;
    if let Some(obj) = body.as_object() {
        for (key, val) in obj {
            if key == "extra_usage" {
                if val.is_object() {
                    extra = Some(ExtraUsage {
                        enabled: val["is_enabled"].as_bool().unwrap_or(false),
                        used_credits: val["used_credits"].as_f64(),
                        monthly_limit: val["monthly_limit"].as_f64(),
                        percent: val["utilization"].as_f64(),
                    });
                }
                continue;
            }
            // Any object carrying a utilization figure is a limit.
            if let Some(pct) = val.get("utilization").and_then(Value::as_f64) {
                limits.push(Limit {
                    key: key.clone(),
                    label: label_for(key),
                    percent: pct,
                    resets_at: val["resets_at"].as_str().map(str::to_string),
                });
            }
        }
    }
    // Session first, then the weekly ones.
    limits.sort_by_key(|l| (l.key != "five_hour", l.key != "seven_day", l.key.clone()));
    Usage {
        plan,
        limits,
        extra,
        updated_at: Some(now_ms()),
        error: None,
    }
}

fn fetch() -> Result<Usage, String> {
    let creds = read_credentials()?;
    let mut res = crate::http::agent()
        .get(USAGE_URL)
        .header("Authorization", &format!("Bearer {}", creds.token))
        .header("anthropic-beta", BETA)
        .header("Accept", "application/json")
        .call()
        .map_err(|e| format!("Network error: {e}"))?;
    let status = res.status().as_u16();
    let body = res.body_mut().read_to_string().unwrap_or_default();
    match status {
        200 => {
            let v: Value = serde_json::from_str(&body)
                .map_err(|_| "Unexpected response from Anthropic".to_string())?;
            Ok(parse(&v, creds.plan))
        }
        401 => Err("Claude Code login expired; open Claude Code to refresh it".into()),
        429 => Err("Rate limited; retrying shortly".into()),
        s => Err(format!("Anthropic returned HTTP {s}")),
    }
}

/// Latest result, so a freshly mounted UI doesn't wait for the next poll.
#[derive(Default)]
pub struct Latest(Mutex<Option<Usage>>);

#[tauri::command]
pub fn claude_usage(latest: State<'_, Latest>) -> Option<Usage> {
    latest.0.lock().unwrap().clone()
}

pub fn spawn_poller(app: AppHandle) {
    std::thread::Builder::new()
        .name("claude-usage".into())
        .spawn(move || {
            let mut last = Usage::default();
            loop {
                match fetch() {
                    Ok(u) => last = u,
                    // Keep showing the last good numbers, flagged with the error.
                    Err(e) => last.error = Some(e),
                }
                *app.state::<Latest>().0.lock().unwrap() = Some(last.clone());
                let _ = app.emit("claude-usage", last.clone());
                let focused = app
                    .get_webview_window("main")
                    .and_then(|w| w.is_focused().ok())
                    .unwrap_or(true);
                std::thread::sleep(if focused {
                    FOCUSED_EVERY
                } else {
                    UNFOCUSED_EVERY
                });
            }
        })
        .expect("failed to start claude usage thread");
}
