# Architecture

neoDEX is a Tauri 2 app.

- **Rust core:** runs shells, reads system data and serves the local control port.
- **Svelte 5 UI:** draws everything in macOS's built-in WebView.
- **Talking to each other:** the UI calls the core through Tauri commands, and the core pushes data to the UI as events or channels.

```
Svelte UI (WKWebView)                                     src/
  Terminal panes ◄── Channel<bytes> ──┐   Panels ◄── events: stats · net · claude-usage · tasks-changed
  File viewer / editor                │   Popups ◄── events: approval-request · quit-requested · cli-request
──────────────────────────────────────┼─────────────────────────────────────────────────────────────
Rust core                             │                   src-tauri/src/
  pty.rs  stats.rs  power.rs  net.rs  fs.rs  claude.rs  tasks.rs  about.rs
  approvals.rs + cli.rs: 127.0.0.1:47821 (Claude Code hook, `neodex` command)
```

## Stack

| Layer | Choice |
|---|---|
| Core | Rust, Tauri 2, `portable-pty`, `sysinfo`, `tiny_http`, `ureq`, `rusqlite` |
| UI | Svelte 5, Vite, TypeScript |
| Terminal | `@xterm/xterm` with the WebGL renderer and the fit addon |
| Editor | CodeMirror 6; markdown through `marked` and `DOMPurify` |
| Charts | Plain `<canvas>` |

Why not Electron: it caused eDEX-UI's weight problem (hundreds of MB of RAM, ~100 MB download). Why not a pure-Rust GPU UI: months of hand-built widgets. Why not Swift: Windows and Linux would need a rewrite.

## Rust core (`src-tauri/src`)

| Module | Owns |
|---|---|
| `lib.rs` | App setup, the macOS menu, quit handling (asks the UI while files are unsaved), single instance, the command list |
| `pty.rs` | One pseudo-terminal per pane running your login shell, plus each pane's folder and foreground program. Sets `NEODEX_PANE` / `NEODEX_PORT` for the CLI. Quits when the last shell exits. |
| `stats.rs` | CPU, memory, swap, temperature and top processes via `sysinfo`. Every 2 s when focused, 5 s otherwise. |
| `power.rs` | Battery details and accessory batteries from `ioreg`; Low Power Mode from `pmset` |
| `net.rs` | Interface, IPv4, ping (TCP to 1.1.1.1), public IP (Cloudflare trace), DNS (`scutil --dns`), throughput |
| `fs.rs` | Directory listing, reading and atomic writing of files, opening files externally, opening folders in installed apps |
| `claude.rs` | Claude plan limits from `api.anthropic.com/api/oauth/usage` (see [integrations](integrations.md)) |
| `approvals.rs` | The local HTTP server on 127.0.0.1:47821: Claude Code's permission hook, and `/cli` routed to `cli.rs` |
| `cli.rs` | The `neodex` control channel: per-launch token, hands requests to the UI and waits for its answer |
| `tasks.rs` | Get It Done's SQLite database: list, add, edit, complete, soft-delete, undo; polls for outside changes |
| `about.rs` | The facts for the This Mac panel (`system_profiler`, `sw_vers`, package counts), read once |

## UI (`src`)

| File | Owns |
|---|---|
| `App.svelte` | Layout, the tab strip, keyboard shortcuts, menu events, session restore |
| `lib/terms.svelte.ts` | Tabs, the split tree of each tab, pane state (running / done / attention), persistence |
| `lib/TermArea.svelte`, `lib/Terminal.svelte` | Pane layout and dividers; one xterm per pane, its shell, bell and OSC notifications |
| `lib/cli.ts` | Answers `neodex` commands (`ls`, `split`, `capture`, …) |
| `lib/state.svelte.ts` | Theme, the current tab, file tabs, `cd` into the focused shell |
| `lib/places.svelte.ts`, `lib/FolderMenu.svelte` | Pinned and frequent folders, the folder menu, opening folders in apps |
| `lib/tasks.svelte.ts`, `lib/TasksView.svelte`, `lib/TaskPanel.svelte` | The task store, the Tasks tab, the panel under Network |
| `lib/SystemPanel.svelte`, `NetworkPanel`, `ClaudePanel`, `AboutPanel`, `FilesPanel` | The panels |
| `lib/FileViewer.svelte` | Code editor, markdown, images; registers unsaved files for the quit prompt |
| `lib/CommandPalette.svelte`, `ApprovalPopup`, `QuitPrompt` | Overlays |
| `lib/themes.ts` | Theme colours, and CSS variables derived from them with contrast checks |

## Where state lives

| State | Kept in |
|---|---|
| Tabs, splits and each pane's folder | `localStorage` (`neodex.terms`); shells start fresh on relaunch |
| Pinned folders, visit counts, last-used app | `localStorage` (`neodex.places`) |
| Theme | `localStorage` (`neodex.theme`) |
| Tasks | Get It Done's database |
| CLI token | `~/Library/Application Support/dev.neodex.app/cli-token` (0600, new each launch) |

## Security notes

- **Bound to localhost:** the HTTP server listens only on 127.0.0.1.
- **Web pages:** requests that carry a browser `Origin` header are refused, so a web page can't reach the permission or `/cli` endpoints.
- **`/cli` token:** `/cli` also needs the per-launch token, which only your user can read. Other local users can't type into your shells.
- **Claude token:** read for each request, sent only to Anthropic, never written to disk and never refreshed.
- **Opening apps:** "Open in app" only opens apps from a fixed list, and only for paths that are folders.
