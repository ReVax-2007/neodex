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
  approvals.rs + cli.rs: 127.0.0.1:47821 (Claude Code and Codex hooks, `neodex` command)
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
| `lib.rs` | App setup, the macOS menu (built from `keys.rs` and rebuilt when the config changes), quit handling (asks the window with unsaved files first), single instance, files and links macOS opens, the command list |
| `windows.rs` | More than one window: creating them (⌘N, a tab dragged out), handing a moved tab to its new window, closing one of several, focus tracking (menu actions and opened files go to the window you used last), Secure Keyboard Entry, background blur |
| `keys.rs` | Every action, its default shortcut, and the `[keybindings]` table applied on top |
| `open.rs` | `ssh://` links, scripts and folders macOS hands neoDEX, turned into "open a tab here" or "run this". Strict checks, since the result is typed into a shell |
| `macos.rs` | The Finder service, secure event input, and Launch Services (default handler for ssh:// and scripts) |
| `tmux.rs` | Running tmux sessions for the palette |
| `pty.rs` | One pseudo-terminal per pane running your login shell, plus each pane's folder and foreground program (and its arguments, for ssh profiles). Output is coalesced and sent to the window that shows the pane; it pauses when the UI falls behind (flow control) and is held while a tab moves between windows. Sets `NEODEX_PANE` / `NEODEX_PORT` for the CLI. zsh, bash and fish shell integration (below). Quits when the last shell exits. |
| `stats.rs` | CPU, memory, swap, temperature and top processes via `sysinfo`. Every 2 s when focused, 5 s otherwise, 30 s while the window is hidden or minimized. Also the process filter (`find_processes`), Quit / Force Quit (`kill_process`), and the window-activity check the other watchers pace themselves with. |
| `power.rs` | Battery details and accessory batteries from `ioreg`; Low Power Mode from `pmset` |
| `net.rs` | Interface, IPv4, ping (TCP to 1.1.1.1), public IP (Cloudflare trace), DNS (`scutil --dns`), throughput. Same 2 / 5 / 30 s pacing as `stats.rs`. |
| `fs.rs` | Directory listing, reading and atomic writing of files, opening files externally, opening folders in installed apps, which paths exist (for ⌘-clickable paths) |
| `claude.rs` | Claude plan limits from `api.anthropic.com/api/oauth/usage` (see [integrations](integrations.md)) |
| `approvals.rs` | The local HTTP server on 127.0.0.1:47821: Claude Code's and Codex's permission hooks, and `/cli` routed to `cli.rs` |
| `cli.rs` | The `neodex` control channel: per-launch token, hands requests to the UI and waits for its answer |
| `tasks.rs` | Get It Done's SQLite database: list, add, edit, complete, soft-delete, undo; polls for outside changes |
| `config.rs` | `~/.config/neodex/config.toml` (parsed and checked, watched for changes) and the folders theme files are read from. Registers `toggle-hotkey` (global-shortcut plugin) |
| `commands.rs` | The Commands panel's lists: aliases from an interactive login shell, most used commands from its history file |
| `about.rs` | The facts for the This Mac panel (`system_profiler`, `sw_vers`, package counts), read once |

## UI (`src`)

| File | Owns |
|---|---|
| `App.svelte` | Layout, the tab strip, keyboard shortcuts, menu events, session restore |
| `lib/terms.svelte.ts` | Tabs, the split tree of each tab, pane state (running / done / attention), persistence (first window only), moving a tab to a new window |
| `lib/keys.ts`, `lib/defaultBindings.ts` | Matching key presses against the shortcuts in effect (the defaults mirror `keys.rs`; a test keeps them equal) |
| `lib/profiles.ts` | Which `[[profiles]]` entry applies to a pane (ssh host from its command line, or its folder) |
| `lib/ligatures.ts` | Character ranges drawn together for font ligatures |
| `lib/TermArea.svelte`, `lib/Terminal.svelte` | Pane layout and dividers; one xterm per pane, its shell, bell and OSC notifications, find bar (⌘F), ⌘-click links, prompt marks |
| `lib/cli.ts` | Answers `neodex` commands (`ls`, `split`, `capture`, …) |
| `lib/state.svelte.ts` | Theme, the current tab, file tabs, `cd` into the focused shell |
| `lib/paths.ts` | Finds path-like words (`src/a.ts:42`) in terminal output for ⌘-click links |
| `lib/places.svelte.ts`, `lib/FolderMenu.svelte` | Pinned and frequent folders, the folder menu, opening folders in apps |
| `lib/tasks.svelte.ts`, `lib/TasksView.svelte`, `lib/TaskPanel.svelte` | The task store, the Tasks tab, the panel under Network |
| `lib/SystemPanel.svelte`, `NetworkPanel`, `ClaudePanel`, `AboutPanel`, `FilesPanel` | The panels |
| `lib/FileViewer.svelte` | Code editor, markdown, images; registers unsaved files for the quit prompt |
| `lib/CommandPalette.svelte`, `ApprovalPopup`, `QuitPrompt`, `ConfirmPrompt` | Overlays. `lib/confirm.svelte.ts` asks ConfirmPrompt a yes/no question (the webview has no `window.confirm`) |
| `lib/commands.svelte.ts`, `lib/CommandsPanel.svelte` | Saved commands, aliases and most used commands; running one in the focused pane |
| `lib/config.svelte.ts` | The config file's state in the UI, hidden panels |
| `lib/themeImport.ts` | Ghostty and `.itermcolors` theme files → neoDEX themes |
| `lib/themes.ts` | Theme colours, and CSS variables derived from them with contrast checks |

## Where state lives

| State | Kept in |
|---|---|
| Tabs, splits and each pane's folder | `localStorage` (`neodex.terms`); shells start fresh on relaunch |
| Each pane's last ~1000 lines | `localStorage` (`neodex.scrollback`, 2 MB in all, keyed like `neodex.terms`); written back above the new shell's output |
| Terminal font size | `localStorage` (`neodex.fontSize`) |
| Pinned folders, visit counts, last-used app | `localStorage` (`neodex.places`) |
| Theme | `localStorage` (`neodex.theme`) |
| Terminal-only mode, saved commands | `localStorage` (`neodex.terminalOnly`, `neodex.commands`) |
| Tasks | Get It Done's database |
| CLI token | `~/Library/Application Support/dev.neodex.app/cli-token` (0600, new each launch) |

## Shell integration

When the shell is zsh, `pty.rs` writes `src-tauri/shell-integration/zshenv.zsh` to `~/Library/Application Support/dev.neodex.app/shell-integration/zsh/.zshenv` and starts zsh with `ZDOTDIR` pointing there (the original goes in `NEODEX_ZDOTDIR`). That file puts `ZDOTDIR` back (or unsets it), sources your own `.zshenv`, and in interactive shells adds `precmd` / `preexec` hooks; your `.zprofile`, `.zshrc` and `.zlogin` then load as usual. Your dotfiles are never edited. Opt out with `NEODEX_SHELL_INTEGRATION=0`.

- **bash** (`shell-integration/bash.bash`): started as `bash --rcfile <file> -i`, since a login shell ignores `--rcfile`. The file reads `/etc/profile` and the first of `~/.bash_profile`, `~/.bash_login`, `~/.profile`, then wraps `PROMPT_COMMAND` (string or array form). Commands are marked with `PS0` on bash 4.4+, or a `DEBUG` trap on older bash (macOS's 3.2) unless you already have one.
- **fish** (`shell-integration/fish.fish`): neoDEX puts its folder first in `XDG_DATA_DIRS` (the original in `NEODEX_XDG_DATA_DIRS`), so fish loads the script from `vendor_conf.d`. It restores `XDG_DATA_DIRS` and hooks `fish_prompt`, `fish_preexec` and `fish_postexec`.
- Other shells start untouched.

The hooks send OSC 7 (the folder, so the pane's cwd updates at once) and OSC 133 A / C / D;status (prompt, command start, command end). The UI uses them for running / finished badges, ⌘↑ / ⌘↓ prompt jumps and a red margin mark on prompts after a failed command. Panes without integration fall back to polling `pty_state` (1.5 s; 5 s with integration; 3× slower while neoDEX is in the background; hidden tabs only after they print something, or not at all with integration).

## Security notes

- **Bound to localhost:** the HTTP server listens only on 127.0.0.1.
- **Web pages:** requests that carry a browser `Origin` header are refused, so a web page can't reach the permission or `/cli` endpoints.
- **`/cli` token:** `/cli` also needs the per-launch token, which only your user can read. Other local users can't type into your shells.
- **Claude token:** read for each request, sent only to Anthropic, never written to disk and never refreshed.
- **Opening apps:** "Open in app" only opens apps from a fixed list, and only for paths that are folders.
