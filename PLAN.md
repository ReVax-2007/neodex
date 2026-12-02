# neoDEX

A fullscreen sci-fi terminal and system monitor for macOS, in the spirit of [eDEX-UI](https://github.com/GitSquared/edex-ui) (archived Oct 2021). The app is **neoDEX**; the terminal command and package names are lowercase `neodex`.

## Why rebuild eDEX-UI

| eDEX-UI problem | Cause | neoDEX approach |
|---|---|---|
| Hundreds of MB RAM, ~100 MB download | Electron bundles Chromium + Node | Tauri: system WebView, ~7 MB app |
| CPU use when idle | Stats gathered by spawning `ps`, `netstat`, … every second | Stats read in-process by Rust (`sysinfo`), pushed to the UI, slower when unfocused |
| Abandoned, unsigned, no Apple Silicon CI | Single maintainer | Native arm64 build |
| Rigid layout | Hard-coded absolute positioning | CSS grid; panels shrink and hide |
| Panels are read-only | Display only | Files open in-app, folders `cd`, drag paths into the terminal |

## Where things are documented

Using neoDEX: [README.md](README.md). The command line: [docs/cli.md](docs/cli.md). Claude Code, notifications and Get It Done: [docs/integrations.md](docs/integrations.md). Stack and modules: [docs/architecture.md](docs/architecture.md). Building and testing: [docs/development.md](docs/development.md).

## Roadmap

| Next | Notes |
|---|---|
| Shell integration | OSC 7 / OSC 133 for instant cwd and per-command blocks |
| Process actions | Kill / filter from the process list |
| Codex approvals | Same popup once Codex is installed and its hook format is confirmed |
| Config file | `~/.config/neodex/config.toml` with live reload; user themes |
| Distribution | Universal build, signing, notarization, auto-update |
| Windows and Linux | ConPTY via portable-pty; WebView2 / WebKitGTK testing |

## Open questions

1. Primary use: daily-driver terminal, a status wall on a second monitor, or both?
2. Touchscreen / on-screen keyboard: needed?
3. Distribution: personal only, or published (needs an Apple Developer account)?
