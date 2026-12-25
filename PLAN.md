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

Using neoDEX: [README.md](README.md). Settings and themes: [docs/configuration.md](legacy/docs/configuration.md). The command line: [docs/cli.md](legacy/docs/cli.md). Claude Code, notifications and Get It Done: [docs/integrations.md](legacy/docs/integrations.md). Stack and modules: [docs/architecture.md](legacy/docs/architecture.md). Building and testing: [docs/development.md](legacy/docs/development.md).

## Native neoDEX

neoDEX is now a native macOS app (Swift, AppKit/SwiftUI, Ghostty's engine), described in the [README](README.md). It has shells that outlive the app, workspaces with tabs, splits and floating panes, layout files, and saved workspaces that can be brought back (the Zellij and tmux ideas), and tools for SSH hosts, broadcasting and output highlighting (from Ashy Terminal). The Tauri app this plan started from is kept in [legacy/](legacy/README.md) as neoDEX Legacy.

## Roadmap

| Next | Notes |
|---|---|
| Gemini CLI and Aider approvals | Gemini CLI's hooks use a different event and decision format; Aider has no approval hook |
| Distribution | Developer ID signing and notarization (needs an Apple Developer account), auto-update, universal build |
| Windows and Linux | ConPTY via portable-pty; WebView2 / WebKitGTK testing |
| tmux control mode (`tmux -CC`) | tmux windows as native tabs, as iTerm2 does. Large: a protocol parser and a second source of panes |
| Native renderer | Text is drawn by xterm.js (WebGL) in a webview. Flow control keeps huge outputs from freezing the UI, but raw throughput and memory stay behind Ghostty's GPU renderer; closing that gap means replacing the web terminal |
| Restore every window | Only the first window's tabs come back after a relaunch |

## Improvements done

| Improvement | Commit |
|---|---|
| Config file (`~/.config/neodex/config.toml`), live reload | fd0ba5f |
| Ghostty and iTerm2 theme import | fd0ba5f |
| Find in scrollback (⌘F), clickable links (⌘-click) | fd0ba5f |
| Terminal text size (⌘= / ⌘- / ⌘0) | fd0ba5f |
| zsh shell integration (OSC 7 / 133): instant `cd`, prompt jumps, failed-command marks | fd0ba5f |
| Scrollback restored after a relaunch | fd0ba5f |
| Less CPU for hidden and unfocused panes | fd0ba5f |
| Terminal only (⌘B), Commands panel, built-in Nerd Font icons | 1956336 |
| `npm run install:app` keeps /Applications in step | cc22f4a |
| Shell integration for bash and fish | Dec 3 batch |
| Codex approval popup | Dec 3 batch |
| Zoom pane (⇧⌘↩), clear (⌘K), copy last command output (⇧⌘A) | Dec 3 batch |
| Ask before closing a pane or tab with a program running | Dec 3 batch |
| Paste protection for multi-line pastes | Dec 3 batch |
| Unicode 11 widths, inline images (imgcat, Sixel) | Dec 3 batch |
| Config: cursor style and blink, scrollback lines, copy-on-select, ⌥ as Alt, paste protection, global show/hide hotkey | Dec 3 batch |
| ⌘-click file paths (opens at the line), OSC 8 hyperlinks | Dec 3, second batch |
| Tab titles from programs (OSC 0 / 2) | Dec 3, second batch |
| Reopen closed tab (⇧⌘T) | Dec 3, second batch |
| Pane focus by direction (⌥⌘ arrows), resize (⌃⌘ arrows), equalize (⌃⌘0) | Dec 3, second batch |
| Broadcast input to all panes in a tab (⌥⌘I) | Dec 3, second batch |
| macOS notifications, visual bell | Dec 3, second batch |
| Multiple windows (⌘N), drag tabs to reorder or out into a new window | Dec 7 batch |
| Finder "New neoDEX Tab Here", `.command` / `.sh` files, `ssh://` links, default terminal | Dec 7 batch |
| Output coalescing and flow control for large outputs | Dec 7 batch |
| Custom keybindings, per-host and per-folder profiles | Dec 7 batch |
| Background transparency and blur, font ligatures, Secure Keyboard Entry | Dec 7 batch |
| tmux session attach from the palette, OSC 52 clipboard | Dec 7 batch |

## Open questions

1. Primary use: daily-driver terminal, a status wall on a second monitor, or both?
2. Touchscreen / on-screen keyboard: needed?
3. Distribution: personal only, or published (needs an Apple Developer account)?
