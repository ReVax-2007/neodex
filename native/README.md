# Native neoDEX

The next neoDEX: a native macOS app instead of a webview. It's built here, beside the current
Tauri app, which stays installed and working until this one does everything it does.

## Parts

| Part | What it is | Takes from |
|---|---|---|
| `neodexd` (Rust, this folder) | A background process that owns every shell. Quitting or crashing the app leaves them running; reopening shows them again. Also keeps workspaces (tabs, splits, floating panes) and saves them so they can be brought back after a reboot. | Zellij and tmux sessions |
| `NeoDEX.app` (Swift, AppKit + SwiftUI) | Windows, tabs, splits, floating panes, the side panels, the command palette and the session manager. | eDEX-UI's look, the current neoDEX |
| libghostty | Ghostty's terminal engine and Metal renderer, one per pane. Each pane runs `neodexd attach-pane <id>`, so the shell lives in `neodexd`, not in the app. | Ghostty |
| Rust core (`core/`, shared with the Tauri app) | Stats, power, network, shell commands, Get It Done tasks, Claude usage and About; approvals and config move in next. `native/corelib` wraps it in a C interface (JSON strings) for Swift. | The current neoDEX |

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

## Building

Ghostty's engine is built from its source, pinned to a release. Both go in `native/vendor/`, which git ignores.

```sh
cd native/vendor
git clone --depth 1 --branch v1.4.0 https://github.com/ghostty-org/ghostty
# Zig 0.17.0 (the version Ghostty 1.4.0 needs) from ziglang.org, unpacked into vendor/zig
xcodebuild -downloadComponent MetalToolchain     # once: Xcode's Metal shader compiler
cd ghostty
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer PATH=../zig:$PATH \
  zig build -Demit-xcframework=true -Demit-macos-app=false -Dxcframework-target=native -Doptimize=ReleaseFast
cd ../.. && ./build.sh          # builds neodexd and corelib, then native/build/NeoDEX.app
```

Run `native/build/NeoDEX.app`. It shows the workspace `main` (or `$NEODEX_WORKSPACE`), starting `neodexd` if needed.

The window is laid out like neoDEX: header with the theme menu, the System panel (clock, CPU, memory, battery, top processes) on the left, tabs and terminals in the middle, below them the Files panel (click a folder to `cd` there, click a file to open it in a tab: text in an editor with ⌘S to save, markdown rendered, images shown; drag a file onto a pane to type its path, pin folders, open a folder in an app), and on the right Network, Commands (click runs one in the focused pane, ⌥-click only types it), Tasks (Get It Done's list), Claude usage and This Mac. The theme comes from `theme` in `~/.config/neodex/config.toml` if set, else the last one picked in the menu; `font-family`, `font-size`, `background-opacity` and `hide-panels` there apply too. The terminals get the theme's colours through Ghostty's engine settings. Anything else for the engine goes in `~/Library/Application Support/neoDEX/engine.conf`, in Ghostty's config format, and wins over neoDEX's.

In the app:

- ⌘T new tab, ⌘D split right, ⇧⌘D split down, ⌥⌘F new floating pane, ⇧⌘F show or hide floating panes, ⌘[ and ⌘] move between panes. These are Ghostty's keybindings (and its copy, paste, font size and the rest), handled by neoDEX.
- Claude Code and Codex permission requests (their `PermissionRequest` hook, see docs/integrations.md) pop up over the window: Esc denies, ⌘↩ allows. If the Tauri neoDEX is running it holds the port, and the requests go there.
- The TASKS tab, after the terminal tabs, is Get It Done's whole list: filters, #tag and @context chips, search, a detail editor with notes, and Get It Done's keys (j k, space, a, e, p, d, u, /; ⌘S saves).
- ⇧⌘P opens the command palette: actions, tabs, themes, saved commands and folders by name.
- ⌘1–⌘9 pick a tab, ⌘B hides or shows the panels, ⌃⌘F toggles full screen.
- ⌘W closes a pane and ends its shell, asking first if a program is running in it. A tab's × does the same for the whole tab.
- ⌘Q quits and leaves every shell running. Opening neoDEX again shows the same tabs, splits and floating panes, each with its output so far.

## Milestones

1. **`neodexd`** (done): sessions, attach, replay, workspaces, layouts, saving and resurrecting.
2. **libghostty build** (done): Ghostty 1.4.0 built as `GhosttyKit.xcframework`.
3. **App shell** (done): AppKit windows, each pane a libghostty surface running `neodexd attach-pane`.
4. **Tabs, splits, floating panes** (done) from `neodexd` workspaces, changed with Ghostty's keybindings. The session manager (⇧⌘S, or SESSION in the header) lists live and saved workspaces: switch this window to one (its shells keep running), start a new one by typing its name, rename, end a workspace's shells (it stays saved), or forget a saved one. The window reopens the last workspace it showed; `NEODEX_WORKSPACE` overrides that for one run. Dragging a divider between split panes saves the sizes to the workspace, so they come back next time.
5. **Panels** in SwiftUI over the shared Rust core. Done: theme, layout, System panel, the right column, Files, command palette, approvals popup, file viewer, TASKS tab.
6. **Parity** with the Tauri app (keybindings, profiles, Finder service, notifications), then switch.

## Limits now

- Replay sends the raw output again, so a full-screen program (vim, htop) comes back after it redraws, which `attach-pane` triggers with a resize. Keeping a libghostty-vt screen per pane in `neodexd` would restore it exactly; that comes with milestone 2.
- Typing goes to the engine key by key; input methods that compose characters (Japanese, Chinese, Korean, and dead keys like ⌥E) aren't wired up yet.
- Only the workspace `main` is shown; other workspaces are reached with `neodexd attach NAME` in a terminal until the session manager exists.
- Resurrection runs each pane's command again in its folder; what the shell had in memory (history, variables) is gone, as with Zellij.
