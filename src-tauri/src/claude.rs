//! Claude plan usage limits, from the same endpoint Claude Code's `/usage` uses.
//!
//! The OAuth token comes from Claude Code's Keychain item ("Claude Code-credentials")
//! via `/usr/bin/security`, so Keychain access is granted to that system tool once
//! instead of to every unsigned rebuild. The token is sent only to api.anthropic.com.
//! neoDEX never refreshes it: that would rotate Claude Code's refresh token and could
//! sign Claude Code out. An expired token waits for Claude Code to refresh it.
//!
//! Every limit in the response is forwarded, so new limit types appear without code changes.
//!
//! Polls every 60 s while the window is focused, 3 min when it isn't and 10 min while it's
//! hidden. On HTTP 429 it waits as long as Retry-After asks, or else backs off 2, 4, 8, 16,
//! 30, 30 … minutes; the first success resets that.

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
const HIDDEN_EVERY: Duration = Duration::from_secs(600);
const BACKOFF_FIRST: Duration = Duration::from_secs(120);
const BACKOFF_MAX: Duration = Duration::from_secs(30 * 60);
/// Bounds on a server-sent Retry-After, so a bogus value neither hammers nor stalls forever.
const RETRY_AFTER_MIN: Duration = Duration::from_secs(60);
const RETRY_AFTER_MAX: Duration = Duration::from_secs(2 * 3600);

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
    /// While rate limited: when the next try happens (ms since the Unix epoch).
    retry_at: Option<u64>,
}

enum FetchError {
    /// HTTP 429, with the server's Retry-After when it sent a usable one.
    RateLimited(Option<Duration>),
    Other(String),
}

impl From<String> for FetchError {
    fn from(e: String) -> Self {
        FetchError::Other(e)
    }
}

/// Retry-After is either delay-seconds or an HTTP-date.
fn parse_retry_after(value: &str, now: SystemTime) -> Option<Duration> {
    let v = value.trim();
    if let Ok(secs) = v.parse::<u64>() {
        return Some(Duration::from_secs(secs));
    }
    let at = chrono::DateTime::parse_from_rfc2822(v).ok()?;
    let at = UNIX_EPOCH + Duration::from_secs(u64::try_from(at.timestamp()).ok()?);
    Some(at.duration_since(now).unwrap_or(Duration::ZERO))
}

/// Wait after the `strikes`-th 429 in a row (1-based) without a Retry-After.
fn backoff(strikes: u32) -> Duration {
    let doublings = strikes.saturating_sub(1).min(16);
    (BACKOFF_FIRST * 2u32.pow(doublings)).min(BACKOFF_MAX)
}

/// How long to wait after a 429.
fn rate_limit_wait(retry_after: Option<Duration>, strikes: u32) -> Duration {
    retry_after
        .map(|d| d.clamp(RETRY_AFTER_MIN, RETRY_AFTER_MAX))
        .unwrap_or_else(|| backoff(strikes))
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
        retry_at: None,
    }
}

fn fetch() -> Result<Usage, FetchError> {
    let creds = read_credentials()?;
    let mut res = crate::http::agent()
        .get(USAGE_URL)
        .header("Authorization", &format!("Bearer {}", creds.token))
        .header("anthropic-beta", BETA)
        .header("Accept", "application/json")
        .call()
        .map_err(|e| format!("Network error: {e}"))?;
    let status = res.status().as_u16();
    if status == 429 {
        let after = res
            .headers()
            .get("retry-after")
            .and_then(|v| v.to_str().ok())
            .and_then(|v| parse_retry_after(v, SystemTime::now()));
        return Err(FetchError::RateLimited(after));
    }
    let body = res.body_mut().read_to_string().unwrap_or_default();
    match status {
        200 => {
            let v: Value = serde_json::from_str(&body)
                .map_err(|_| "Unexpected response from Anthropic".to_string())?;
            Ok(parse(&v, creds.plan))
        }
        401 => Err("Claude Code login expired; open Claude Code to refresh it"
            .to_string()
            .into()),
        s => Err(format!("Anthropic returned HTTP {s}").into()),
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
            // 429s in a row; any success resets it.
            let mut strikes = 0u32;
            loop {
                let mut hold = None;
                match fetch() {
                    Ok(u) => {
                        last = u;
                        strikes = 0;
                    }
                    // Keep showing the last good numbers, flagged with the error.
                    Err(FetchError::RateLimited(after)) => {
                        strikes += 1;
                        let wait = rate_limit_wait(after, strikes);
                        last.error = Some("Rate limited by Anthropic".into());
                        last.retry_at = Some(now_ms() + wait.as_millis() as u64);
                        hold = Some(wait);
                    }
                    Err(FetchError::Other(e)) => {
                        last.error = Some(e);
                        last.retry_at = None;
                    }
                }
                *app.state::<Latest>().0.lock().unwrap() = Some(last.clone());
                let _ = app.emit("claude-usage", last.clone());
                match hold {
                    // Rate limited: wait it out even if the window comes to the front.
                    Some(wait) => std::thread::sleep(wait),
                    None => crate::stats::pace(&app, |a| {
                        use crate::stats::Activity::*;
                        match a {
                            Focused => FOCUSED_EVERY,
                            Unfocused => UNFOCUSED_EVERY,
                            Hidden => HIDDEN_EVERY,
                        }
                    }),
                }
            }
        })
        .expect("failed to start claude usage thread");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn backoff_doubles_from_two_minutes_and_caps_at_thirty() {
        let mins: Vec<u64> = (1..=7).map(|n| backoff(n).as_secs() / 60).collect();
        assert_eq!(mins, [2, 4, 8, 16, 30, 30, 30]);
        assert_eq!(backoff(u32::MAX), BACKOFF_MAX);
    }

    #[test]
    fn retry_after_seconds_and_http_date() {
        let now = UNIX_EPOCH + Duration::from_secs(1_445_412_480); // Wed, 21 Oct 2015 07:28:00 GMT
        assert_eq!(
            parse_retry_after(" 120 ", now),
            Some(Duration::from_secs(120))
        );
        assert_eq!(
            parse_retry_after("Wed, 21 Oct 2015 07:33:00 GMT", now),
            Some(Duration::from_secs(300))
        );
        assert_eq!(
            parse_retry_after("Wed, 21 Oct 2015 07:00:00 GMT", now),
            Some(Duration::ZERO)
        );
        assert_eq!(parse_retry_after("soon", now), None);
        assert_eq!(parse_retry_after("-5", now), None);
    }

    #[test]
    fn retry_after_wins_over_backoff_within_bounds() {
        assert_eq!(
            rate_limit_wait(Some(Duration::from_secs(600)), 5),
            Duration::from_secs(600)
        );
        assert_eq!(rate_limit_wait(Some(Duration::ZERO), 1), RETRY_AFTER_MIN);
        assert_eq!(
            rate_limit_wait(Some(Duration::from_secs(86_400)), 1),
            RETRY_AFTER_MAX
        );
        assert_eq!(rate_limit_wait(None, 3), Duration::from_secs(8 * 60));
    }
}
