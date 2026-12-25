//! Output highlighting for `attach-pane`: colours IP addresses, URLs, UUIDs, errors,
//! warnings and a few command outputs (ping, git, systemctl, docker) as they pass through,
//! so no shell config is needed, even over ssh.
//!
//! Only plain text the program left in the default colour is touched; escape sequences pass
//! through unchanged, and nothing is coloured while a full-screen program (alternate screen)
//! runs. A match split across two reads isn't coloured.
//!
//! On while `<neodexd dir>/highlight` exists (the app's palette toggles it). Your own rules
//! go in `~/.config/neodex/highlight.toml`, before the built-in ones:
//!
//! ```toml
//! builtin = true            # false: only your rules
//! [[rule]]
//! pattern = '\bprod-[a-z0-9-]+'   # a regular expression
//! color = "magenta"         # black red green yellow blue magenta cyan white, bright-…
//! command = "kubectl"       # only in this program's output; or a list. Leave out for all.
//! ```

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use regex::bytes::Regex;
use serde::Deserialize;

const BUILTIN: &[(&str, &str)] = &[
    // Problems first, so "error" inside a longer match still wins where it starts first.
    (r"(?i)\b(error|errors|failed|failure|fatal|denied|refused|panic(ked)?|unreachable|timed out|exception|traceback|not found|no such file or directory|inactive \(dead\)|exited \(\d+\))\b", "red"),
    (r"(?i)\b(warn|warning|warnings|deprecated|retrying|degraded)\b", "yellow"),
    (r"(?i)\b(ok|success|succeeded|passed|done|active \(running\)|up \d+ \w+|healthy|enabled)\b", "green"),
    (r#"\bhttps?://[^\s<>"'`]+"#, "blue"),
    (r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b", "magenta"),
    (r"\b(?:\d{1,3}\.){3}\d{1,3}(?:/\d{1,2})?(?::\d{1,5})?\b", "cyan"),
    (r"\b(?:[0-9a-fA-F]{1,4}:){4,7}[0-9a-fA-F]{1,4}\b", "cyan"),
    (r"\b(?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}\b", "cyan"),
    // ping: time=12.3 ms; git status; diff stats.
    (r"\btime[=<][\d.]+ ?ms\b", "green"),
    (r"(?m)^\s*(modified|deleted|renamed|both modified):", "yellow"),
    (r"(?m)^\s*new file:", "green"),
];

/// Built-in rules for one program's output.
const BUILTIN_FOR: &[(&str, &str, &str)] = &[
    ("kubectl", r"\b(CrashLoopBackOff|ImagePullBackOff|ErrImagePull|OOMKilled|Evicted|Error|NotReady)\b", "red"),
    ("kubectl", r"\b(Pending|ContainerCreating|Terminating|Unknown)\b", "yellow"),
    ("kubectl", r"\b(Running|Completed|Ready|Bound|Active)\b", "green"),
    ("docker", r"\b(Exited|Dead|unhealthy)\b", "red"),
    ("docker", r"\b(Restarting|Paused|Created)\b", "yellow"),
    ("df", r"\b(9\d|100)%", "red"),
    ("df", r"\b[78]\d%", "yellow"),
];

#[derive(Deserialize, Default)]
struct UserFile {
    #[serde(default)]
    builtin: Option<bool>,
    #[serde(default)]
    rule: Vec<UserRule>,
}

#[derive(Deserialize)]
struct UserRule {
    pattern: String,
    color: String,
    #[serde(default)]
    command: Commands,
}

#[derive(Deserialize, Default)]
#[serde(untagged)]
enum Commands {
    #[default]
    All,
    One(String),
    Some(Vec<String>),
}

fn sgr(color: &str) -> Option<u8> {
    let (bright, name) = match color.strip_prefix("bright-") {
        Some(n) => (true, n),
        None => (false, color),
    };
    let base = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"]
        .iter()
        .position(|c| *c == name)? as u8;
    Some(if bright { 90 + base } else { 30 + base })
}

/// Every rule, with the programs it's for (none: all of them).
pub struct RuleBook(Vec<(String, u8, Vec<String>)>);

impl RuleBook {
    /// The user's rules (if `path` holds any) then the built-in ones, a program's own before
    /// the general ones. Problems with the user's file are returned alongside the rules that
    /// did load.
    pub fn load(path: &Path) -> (RuleBook, Vec<String>) {
        let mut problems = Vec::new();
        let user: UserFile = match std::fs::read_to_string(path) {
            Ok(text) => toml::from_str(&text).unwrap_or_else(|e| {
                problems.push(format!("{}: {e}", path.display()));
                UserFile::default()
            }),
            Err(_) => UserFile::default(),
        };
        let mut rules = Vec::new();
        for r in user.rule {
            match (Regex::new(&r.pattern), sgr(&r.color)) {
                (Ok(_), Some(c)) => rules.push((r.pattern, c, match r.command {
                    Commands::All => vec![],
                    Commands::One(c) => vec![c],
                    Commands::Some(l) => l,
                })),
                (Err(e), _) => problems.push(format!("pattern {:?}: {e}", r.pattern)),
                (_, None) => problems.push(format!("color {:?} isn't one of black red green yellow blue magenta cyan white (or bright-…)", r.color)),
            }
        }
        let builtin = Self::builtin();
        // Patterns that are fine alone can still clash once joined (two groups with one name).
        if let Err(e) = Rules::new(&rules.iter().map(|r| (r.0.as_str(), r.1)).collect::<Vec<_>>()) {
            problems.push(format!("your patterns don't work together, so none of them are used: {e}"));
            return (builtin, problems);
        }
        if user.builtin.unwrap_or(true) {
            rules.extend(builtin.0);
        }
        (RuleBook(rules), problems)
    }

    fn builtin() -> RuleBook {
        let own = BUILTIN_FOR.iter().map(|(cmd, p, c)| (p.to_string(), sgr(c).unwrap(), vec![cmd.to_string()]));
        let all = BUILTIN.iter().map(|(p, c)| (p.to_string(), sgr(c).unwrap(), vec![]));
        RuleBook(own.chain(all).collect())
    }

    /// Whether some rule is for `program` alone.
    fn mentions(&self, program: &str) -> bool {
        self.0.iter().any(|(_, _, cmds)| cmds.iter().any(|c| c == program))
    }

    fn rules_for(&self, program: &str) -> Rules {
        let used: Vec<_> = self.0.iter()
            .filter(|(_, _, cmds)| cmds.is_empty() || cmds.iter().any(|c| c == program))
            .map(|(p, c, _)| (p.as_str(), *c))
            .collect();
        Rules::new(&used).unwrap_or_else(|_| Rules::new(&[]).expect("no rules at all"))
    }
}

/// The rules in use: one regex of alternated groups, and each group's colour.
struct Rules {
    re: Regex,
    colors: Vec<u8>,
}

impl Rules {
    fn new(rules: &[(&str, u8)]) -> Result<Rules, regex::Error> {
        let joined = if rules.is_empty() {
            "[^\\s\\S]".to_string() // matches nothing
        } else {
            rules.iter().enumerate().map(|(i, (p, _))| format!("(?P<r{i}>{p})")).collect::<Vec<_>>().join("|")
        };
        Ok(Rules { re: Regex::new(&joined)?, colors: rules.iter().map(|r| r.1).collect() })
    }

    /// `text` with its matches wrapped in colour.
    fn paint(&self, text: &[u8], out: &mut Vec<u8>) {
        let mut at = 0;
        for caps in self.re.captures_iter(text) {
            let m = caps.get(0).expect("whole match");
            if m.start() == m.end() {
                continue;
            }
            let Some(i) = (0..self.colors.len()).find(|i| caps.name(&format!("r{i}")).is_some()) else { continue };
            out.extend_from_slice(&text[at..m.start()]);
            out.extend_from_slice(format!("\x1b[{}m", self.colors[i]).as_bytes());
            out.extend_from_slice(m.as_bytes());
            out.extend_from_slice(b"\x1b[39m");
            at = m.end();
        }
        out.extend_from_slice(&text[at..]);
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum Esc {
    None,
    /// Just read ESC.
    Start,
    /// CSI: ESC [ … final byte.
    Csi,
    /// OSC, DCS, APC, PM, SOS: up to BEL or ESC \.
    Str,
    /// Inside one of those, just read ESC (a backslash ends it).
    StrEnding,
    /// ESC plus intermediates (e.g. `ESC ( B`): one more byte.
    Intermediate,
}

/// Streams a pane's output, colouring plain text.
pub struct Highlighter {
    book: RuleBook,
    /// Compiled for each program with rules of its own; "" is for the rest.
    compiled: HashMap<String, Rules>,
    /// Which of those is in use.
    program: String,
    esc: Esc,
    seq: Vec<u8>,
    alt_screen: bool,
    /// The program set its own foreground colour.
    coloured: bool,
    flag: PathBuf,
    on: bool,
    checked: Option<Instant>,
}

impl Highlighter {
    pub fn new(book: RuleBook, flag: PathBuf) -> Self {
        let compiled = HashMap::from([(String::new(), book.rules_for(""))]);
        Highlighter { book, compiled, program: String::new(), esc: Esc::None, seq: Vec::new(), alt_screen: false, coloured: false, flag, on: false, checked: None }
    }

    /// The output that follows is this program's ("": the shell's).
    pub fn set_program(&mut self, name: &str) {
        self.program = if self.book.mentions(name) { name.to_string() } else { String::new() };
        if !self.compiled.contains_key(&self.program) {
            self.compiled.insert(self.program.clone(), self.book.rules_for(&self.program));
        }
    }

    /// Whether highlighting is on: the flag file, looked at twice a second at most.
    fn enabled(&mut self) -> bool {
        if self.checked.is_none_or(|t| t.elapsed() > Duration::from_millis(500)) {
            self.on = self.flag.exists();
            self.checked = Some(Instant::now());
        }
        self.on
    }

    /// `data` as it should reach the screen.
    pub fn process(&mut self, data: &[u8]) -> Vec<u8> {
        let on = self.enabled();
        let mut out = Vec::with_capacity(data.len() + 64);
        let mut text_start = None::<usize>;
        let flush = |hl: &Highlighter, text: &[u8], out: &mut Vec<u8>| {
            if on && !hl.alt_screen && !hl.coloured {
                hl.compiled[&hl.program].paint(text, out);
            } else {
                out.extend_from_slice(text);
            }
        };
        for (i, &b) in data.iter().enumerate() {
            if self.esc == Esc::None {
                if b == 0x1b {
                    if let Some(s) = text_start.take() {
                        flush(self, &data[s..i], &mut out);
                    }
                    self.esc = Esc::Start;
                    self.seq.clear();
                    self.seq.push(b);
                } else if text_start.is_none() {
                    text_start = Some(i);
                }
                continue;
            }
            self.seq.push(b);
            self.esc = match (self.esc, b) {
                (Esc::Start, b'[') => Esc::Csi,
                (Esc::Start, b']' | b'P' | b'_' | b'^' | b'X') => Esc::Str,
                (Esc::Start, 0x20..=0x2f) => Esc::Intermediate,
                (Esc::Start, _) | (Esc::Intermediate, _) => Esc::None,
                (Esc::Csi, 0x40..=0x7e) => {
                    self.csi_done();
                    Esc::None
                }
                (Esc::Csi, _) => Esc::Csi,
                (Esc::Str, 0x07) => Esc::None,
                (Esc::Str, 0x1b) => Esc::StrEnding,
                (Esc::Str, _) => Esc::Str,
                (Esc::StrEnding, b'\\') => Esc::None,
                (Esc::StrEnding, _) => Esc::Str,
                (Esc::None, _) => unreachable!(),
            };
            if self.esc == Esc::None {
                out.extend_from_slice(&self.seq);
                self.seq.clear();
            } else if self.seq.len() > 4096 && self.esc != Esc::Str && self.esc != Esc::StrEnding {
                // Not a sequence we understand: pass it on as it is.
                out.extend_from_slice(&self.seq);
                self.seq.clear();
                self.esc = Esc::None;
            }
        }
        if let Some(s) = text_start {
            flush(self, &data[s..], &mut out);
        }
        // An unfinished string sequence (a long OSC) is passed on now; the rest follows.
        if matches!(self.esc, Esc::Str | Esc::StrEnding) && !self.seq.is_empty() {
            out.extend_from_slice(&self.seq);
            self.seq.clear();
        }
        out
    }

    /// A finished CSI sequence in `self.seq`: track SGR colour and the alternate screen.
    fn csi_done(&mut self) {
        let s = &self.seq[2..];
        let Some((&last, params)) = s.split_last() else { return };
        match last {
            b'm' => {
                let params = String::from_utf8_lossy(params);
                let mut it = params.split([';', ':']).map(|p| p.parse::<u32>().unwrap_or(0));
                if params.is_empty() {
                    self.coloured = false;
                }
                while let Some(p) = it.next() {
                    match p {
                        0 | 39 => self.coloured = false,
                        30..=37 | 90..=97 => self.coloured = true,
                        38 => {
                            self.coloured = true;
                            match it.next() {
                                Some(5) => { it.next(); }
                                Some(2) => { it.next(); it.next(); it.next(); }
                                _ => {}
                            }
                        }
                        48 | 58 => match it.next() {
                            Some(5) => { it.next(); }
                            Some(2) => { it.next(); it.next(); it.next(); }
                            _ => {}
                        },
                        _ => {}
                    }
                }
            }
            b'h' | b'l' if params.first() == Some(&b'?') => {
                let on = last == b'h';
                let modes = String::from_utf8_lossy(&params[1..]);
                if modes.split(';').any(|m| matches!(m, "1049" | "1047" | "47")) {
                    self.alt_screen = on;
                }
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hl() -> Highlighter {
        let dir = tempfile::tempdir().unwrap();
        let flag = dir.path().join("highlight");
        std::fs::write(&flag, "").unwrap();
        let (rules, _) = RuleBook::load(Path::new("/nonexistent"));
        let mut h = Highlighter::new(rules, flag);
        h.on = true;
        h.checked = Some(Instant::now() + Duration::from_secs(3600));
        std::mem::forget(dir);
        h
    }

    fn s(v: Vec<u8>) -> String {
        String::from_utf8(v).unwrap()
    }

    #[test]
    fn colours_plain_text() {
        let mut h = hl();
        assert_eq!(s(h.process(b"ping 10.0.0.1 failed\r\n")), "ping \x1b[36m10.0.0.1\x1b[39m \x1b[31mfailed\x1b[39m\r\n");
        assert_eq!(
            s(h.process(b"see https://example.com/a?b=1 now")),
            "see \x1b[34mhttps://example.com/a?b=1\x1b[39m now"
        );
    }

    #[test]
    fn leaves_coloured_text_and_sequences_alone() {
        let mut h = hl();
        let colored = b"\x1b[31merror 1.2.3.4\x1b[0m then error";
        assert_eq!(s(h.process(colored)), "\x1b[31merror 1.2.3.4\x1b[0m then \x1b[31merror\x1b[39m");
        // An OSC title containing a match isn't touched, even split across reads.
        assert_eq!(s(h.process(b"\x1b]0;error 1.2")), "\x1b]0;error 1.2");
        assert_eq!(s(h.process(b".3.4\x07ok")), ".3.4\x07\x1b[32mok\x1b[39m");
        // A CSI split across reads stays whole.
        assert_eq!(s(h.process(b"\x1b[3")), "");
        assert_eq!(s(h.process(b"8;5;1merror\x1b[39m error")), "\x1b[38;5;1merror\x1b[39m \x1b[31merror\x1b[39m");
    }

    #[test]
    fn rules_for_one_program() {
        let dir = tempfile::tempdir().unwrap();
        let f = dir.path().join("highlight.toml");
        std::fs::write(&f, "[[rule]]\npattern = 'web-\\d+'\ncolor = 'magenta'\ncommand = ['kubectl', 'k9s']\n").unwrap();
        let (book, problems) = RuleBook::load(&f);
        assert!(problems.is_empty(), "{problems:?}");
        let mut h = hl();
        h.compiled = HashMap::from([(String::new(), book.rules_for(""))]);
        h.book = book;
        assert_eq!(s(h.process(b"web-1 Running")), "web-1 Running");
        h.set_program("kubectl");
        assert_eq!(s(h.process(b"web-1 Running")), "\x1b[35mweb-1\x1b[39m \x1b[32mRunning\x1b[39m");
        h.set_program("");
        assert_eq!(s(h.process(b"web-1 Running")), "web-1 Running");
    }

    #[test]
    fn nothing_on_the_alternate_screen() {
        let mut h = hl();
        assert_eq!(s(h.process(b"\x1b[?1049herror")), "\x1b[?1049herror");
        assert_eq!(s(h.process(b"\x1b[?1049lerror")), "\x1b[?1049l\x1b[31merror\x1b[39m");
    }

    #[test]
    fn off_without_the_flag() {
        let (rules, _) = RuleBook::load(Path::new("/nonexistent"));
        let mut h = Highlighter::new(rules, PathBuf::from("/nonexistent/flag"));
        assert_eq!(s(h.process(b"error 1.2.3.4")), "error 1.2.3.4");
    }

    #[test]
    fn user_rules_come_first_and_bad_ones_are_reported() {
        let dir = tempfile::tempdir().unwrap();
        let f = dir.path().join("highlight.toml");
        std::fs::write(&f, "builtin = false\n[[rule]]\npattern = 'prod-\\w+'\ncolor = 'bright-magenta'\n[[rule]]\npattern = '('\ncolor = 'red'\n[[rule]]\npattern = 'x'\ncolor = 'pink'\n").unwrap();
        let (rules, problems) = RuleBook::load(&f);
        assert_eq!(problems.len(), 2, "{problems:?}");
        let mut out = Vec::new();
        rules.rules_for("").paint(b"on prod-db error", &mut out);
        assert_eq!(s(out), "on \x1b[95mprod-db\x1b[39m error");

        // Each fine alone, not together: reported, and the built-in rules still work.
        std::fs::write(&f, "[[rule]]\npattern = '(?P<h>a)'\ncolor = 'red'\n[[rule]]\npattern = '(?P<h>b)'\ncolor = 'red'\n").unwrap();
        let (rules, problems) = RuleBook::load(&f);
        assert_eq!(problems.len(), 1, "{problems:?}");
        let mut out = Vec::new();
        rules.rules_for("").paint(b"error", &mut out);
        assert_eq!(s(out), "\x1b[31merror\x1b[39m");
    }
}
