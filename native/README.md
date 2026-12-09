# Native neoDEX

The next neoDEX: a native macOS app instead of a webview. It's built here, beside the current
Tauri app, which stays installed and working until this one does everything it does.

## Parts

| Part | What it is | Takes from |
|---|---|---|
| `neodexd` (Rust, this folder) | A background process that owns every shell. Quitting or crashing the app leaves them running; reopening shows them again. Also keeps workspaces (tabs, splits, floating panes) and saves them so they can be brought back after a reboot. | Zellij and tmux sessions |
| `NeoDEX.app` (Swift, AppKit + SwiftUI) | Windows, tabs, splits, floating panes, the side panels, the command palette and the session manager. | eDEX-UI's look, the current neoDEX |
| libghostty | Ghostty's terminal engine and Metal renderer, one per pane. Each pane runs `neodexd attach-pane <id>`, so the shell lives in `neodexd`, not in the app. | Ghostty |
| Rust core (`src-tauri/src`, moved into a shared crate) | Stats, network, approvals server, Get It Done tasks, config, the `neodex` CLI. Called from Swift through a C interface. | The current neoDEX |

## Zellij ideas, and where they live

- **Sessions survive quitting:** `neodexd` owns the PTYs. A pane's output since it started (the last 1 MB) is replayed when something attaches to it again.
- **Workspaces and the session manager:** a workspace is a named set of tabs, like a Zellij session. `neodexd ls` lists live ones and saved ones. A saved one (after a reboot, or `kill`) can be brought back with `resurrect`: same tabs and splits, each pane in its last folder, running its command again.
- **Layout files:** TOML files describing tabs, splits (with sizes), floating panes, folders and commands, like Zellij's KDL layouts. `neodexd new api --layout ~/.config/neodex/layouts/api.toml`.
- **Floating panes:** part of the layout model (position and size in percent of the tab); the app draws them over the tiled panes.

## Layout files

```toml
cwd = "~/code/api"          # default folder for every pane

[[tabs]]
name = "dev"
direction = "right"         # children side by side ("down": stacked)

  [[tabs.panes]]
  run = "npm run dev"
  size = 60                 # percent of the tab

  [[tabs.panes]]
  direction = "down"
    [[tabs.panes.panes]]
    run = "git status"
    [[tabs.panes.panes]]
    cwd = "~/code/api/tests"

  [[tabs.floating]]
  run = "htop"
  x = 60                    # percent from the left / top
  y = 10
  width = 35
  height = 50

[[tabs]]
name = "logs"
  [[tabs.panes]]
  run = "tail -f log/development.log"
```

## Milestones

1. **`neodexd`** (done): sessions, attach, replay, workspaces, layouts, saving and resurrecting.
2. **libghostty build:** Ghostty's source pinned to a release, built as `GhosttyKit.xcframework` (needs Zig and Xcode).
3. **App shell:** one window, one libghostty pane attached to `neodexd`.
4. **Tabs, splits, floating panes** from `neodexd` workspaces; the session manager.
5. **Panels** in SwiftUI over the shared Rust core; command palette; approvals popup.
6. **Parity** with the Tauri app (keybindings, profiles, Finder service, notifications), then switch.

## Limits now

- Replay sends the raw output again, so a full-screen program (vim, htop) comes back after it redraws, which `attach-pane` triggers with a resize. Keeping a libghostty-vt screen per pane in `neodexd` would restore it exactly; that comes with milestone 2.
- Resurrection runs each pane's command again in its folder; what the shell had in memory (history, variables) is gone, as with Zellij.
