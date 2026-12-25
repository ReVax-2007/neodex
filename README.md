# neoDEX

A sci-fi terminal and system monitor for macOS, in the spirit of [eDEX-UI](https://github.com/GitSquared/edex-ui). It shows your shell in the middle and your Mac around it: CPU, memory, battery, processes, network, files, tasks and Claude usage.

This is the native version. It has no web view and no Chromium:

- The window is AppKit and SwiftUI.
- Each terminal is drawn by [Ghostty](https://ghostty.org)'s engine (libghostty) on the GPU with Metal.
- Your shells live in a small background service, `neodexd`, so they keep running when you quit the app. This works like [Zellij](https://zellij.dev) and tmux sessions.

The earlier version, a Tauri app with a Svelte UI in a web view, lives on in [`legacy/`](legacy) as **neoDEX Legacy**. It still builds, installs and runs, and it still has a few things the native app doesn't yet (see [Status and known limits](#status-and-known-limits)). The two share the Rust core in [`core/`](core), the config file and the Get It Done task list. [The two apps](#the-two-apps) explains how to build and run each one, and how they live side by side.

```
┌ header: neoDEX · folder ······················ SESSION main · TERMINAL ONLY · THEME ┐
├ System ──────┐┌ tab · tab · TASKS · + ─────────────┐┌ Network status ─────────────┤
│ clock        ││                                    ││ Network traffic             │
│ CPU          ││   terminals: tabs, splits,         ││ Commands                    │
│ Memory       ││   floating panes (Ghostty engine)  ││ Tasks                       │
│ Battery      │├ Filesystem ────────────────────────┤│ Claude usage                │
│ Processes    ││ pinned · frequent · grid · disk    ││ This Mac                    │
└──────────────┘└────────────────────────────────────┘└─────────────────────────────┘
```

## Contents

- [The two apps](#the-two-apps)
- [What it does](#what-it-does)
- [How it fits together](#how-it-fits-together)
- [Requirements](#requirements)
- [Installing](#installing)
- [Running](#running)
- [Using it](#using-it)
- [Workspaces and sessions](#workspaces-and-sessions)
- [Layout files](#layout-files)
- [The `neodex` command](#the-neodex-command)
- [The `neodexd` command](#the-neodexd-command)
- [Configuration](#configuration)
- [Claude Code and Codex approvals](#claude-code-and-codex-approvals)
- [Files it reads and writes](#files-it-reads-and-writes)
- [Environment variables](#environment-variables)
- [Troubleshooting](#troubleshooting)
- [Uninstalling](#uninstalling)
- [Development](#development)
- [Status and known limits](#status-and-known-limits)
- [License](#license)

## The two apps

| | **neoDEX** (native, this folder) | **neoDEX Legacy** ([`legacy/`](legacy)) |
|---|---|---|
| Made with | Swift (AppKit + SwiftUI), Ghostty's engine, Rust | Tauri 2, Svelte 5, xterm.js, Rust |
| Source | `app/`, `neodexd/`, `corelib/`, `core/` | `legacy/src/`, `legacy/src-tauri/`, `core/` |
| Build output | `build/neoDEX.app` | `legacy/src-tauri/target/release/bundle/macos/neoDEX Legacy.app` |
| Installed as | `/Applications/neoDEX.app` | `/Applications/neoDEX Legacy.app` |
| Bundle id (its settings) | `com.neodex.native` | `dev.neodex.app` |
| Command-line tool | `neodex` / `neo` (opens it in a folder), `neodexd` (workspaces) | `neo` / `neodex` (opens and controls the app) |
| Needs to build | Xcode, Rust, Zig, Ghostty's source (`install.sh` gets them) | Xcode Command Line Tools, Rust, Node.js 20.19+ |

### Quick start: native

With Homebrew (a prebuilt app, nothing to compile):

```bash
brew install --cask revax-2007/neodex/neodex
```

Or build it from source:

```bash
./install.sh
```

```bash
open -a neoDEX
```

`install.sh` checks for everything the build needs and asks before installing anything that's missing. See [Installing](#installing).

### Quick start: legacy

```bash
cd legacy && npm install
```

```bash
cd legacy && npm run install:app
```

```bash
open -a "neoDEX Legacy"
```

To also get the `neo` command for the legacy app:

```bash
cd legacy && npm run install:cli
```

Everything else about the legacy app (its keys, `neo` commands, config file, development) is in [legacy/README.md](legacy/README.md) and [legacy/docs/](legacy/docs).

### All the commands

Run these from the repository root.

| To | Native | Legacy |
|---|---|---|
| Build | `./build.sh` | `(cd legacy && npm run build:app)` |
| Build for development | `./build.sh debug` | `(cd legacy && npm run tauri dev)` (runs it with hot reload) |
| Install to /Applications | `./install.sh` (first time, or to update), or `./build.sh install` | `(cd legacy && npm run install:app)` |
| Run the build | `./build.sh run`, or `open build/neoDEX.app` | `open "legacy/src-tauri/target/release/bundle/macos/neoDEX Legacy.app"`, or `neo` |
| Run the installed app | `open -a neoDEX` | `open -a "neoDEX Legacy"` |
| Test | `(cd core && cargo test)` and `(cd neodexd && cargo test)` | `(cd legacy && npm test && npm run check)` and `(cd legacy/src-tauri && cargo test --lib)` |
| Make a DMG for another Mac | (not yet) | `(cd legacy && npm run build:dmg)` |

### Using both

Both apps can be installed and open at the same time. They don't share windows, tabs or shells. They do share:

- **`~/.config/neodex/config.toml`:** both read it, so a theme or font set there applies to both.
- **Get It Done's tasks:** a change in one shows in the other within a couple of seconds.
- **Port 47821:** whichever app starts first gets Claude Code and Codex approval popups. The legacy app also uses this port for its `neo` command, so `neo` can't control neoDEX Legacy while the native app holds the port. Quit the native app, or start the legacy one first, if you use `neo`.

Shells in the native app survive quitting it. Shells in the legacy app end when it quits; it restores their tabs, folders and recent output on the next launch instead.

## What it does

- **A real terminal.** Ghostty's engine handles everything: colours, true colour, ligatures, mouse, selection, scrollback, links and Unicode, rendered with Metal.
- **Shells that outlive the window.** Quit neoDEX with ⌘Q, or let it crash, and every shell keeps running. When you reopen it, the same tabs, splits and floating panes come back, each showing its recent output.
- **Workspaces you can switch between.** Each workspace is a named set of tabs, like a Zellij session. Switch with ⇧⌘S. The one you leave keeps running.
- **Saved and restorable.** Workspaces are saved to disk every 10 seconds. After a reboot, a saved workspace comes back with the same tabs and splits, each pane in its last folder, running its command again.
- **Layout files.** You can describe a workspace in TOML (tabs, splits with sizes, floating panes, folders, commands) and start it with one command.
- **Tabs, splits and floating panes.** Splits run side by side or stacked, and divider drags are saved. Floating panes sit over the tiled ones.
- **The panels around the terminal:**
  - **System:** clock, date, uptime, CPU per core group, temperature, memory, swap, battery and top processes.
  - **Network:** status, IP, ping, public IP, DNS and traffic.
  - **Commands:** your saved commands, shell aliases and most-used commands.
  - **Tasks:** your Get It Done list.
  - **Claude usage:** your plan limits.
  - **This Mac:** a neofetch-style summary.
  - **Filesystem:** the focused pane's folder.
- **A file viewer and editor.** Click a file to open it in a tab:
  - text opens in an editor with syntax colouring, and ⌘S saves;
  - markdown is shown rendered;
  - images are shown.
- **A TASKS tab.** This is the whole Get It Done list, with filters, search, tags and Get It Done's keys.
- **A command palette** (⇧⌘P) for actions, tabs, themes, saved commands and folders.
- **Approval popups** for Claude Code and Codex permission requests.
- **21 themes**, matching the legacy app.

## How it fits together

| Part | Language | What it does |
|---|---|---|
| `neodexd` ([`neodexd/`](neodexd)) | Rust | The background service. It owns every shell (one pseudo-terminal per pane), keeps each pane's last 1 MB of output, and keeps workspaces and saves them. It talks over a Unix socket that only you can open. It's started automatically, and it's also a command-line tool. |
| `neoDEX.app` ([`app/`](app)) | Swift (AppKit + SwiftUI) | The window, tabs, splits, floating panes, panels, palette, session manager, file viewer and approvals popup. |
| libghostty ([`vendor/ghostty`](vendor), built from source) | Zig | Ghostty's terminal engine and Metal renderer, one per pane. Each pane runs `neodexd attach-pane <id>`, so the shell itself lives in `neodexd`, not in the app. |
| `neodex-core` ([`core/`](core)) | Rust | Stats, battery, network, processes, files, shell commands, tasks, Claude usage, About and approvals. The legacy app uses it too. |
| `corelib` ([`corelib/`](corelib)) | Rust | Wraps `neodex-core` in a small C interface (JSON strings) that Swift links against. |

When you open a tab:

1. The app asks `neodexd` to start a shell.
2. `neodexd` starts it and gives it an id.
3. The app creates a Ghostty surface whose "program" is `neodexd attach-pane <id>`.

Keys go from Ghostty to the shell through `neodexd`, and output comes back the same way. When the app quits, only the `attach-pane` processes end. The shells stay with `neodexd`.

## Requirements

- **macOS 13 (Ventura) or newer**, on Apple silicon. The build makes an arm64 app; Intel isn't built or tested.
- **Xcode** (the full app, not just the Command Line Tools), for Swift 5.9 or newer and the Metal shader compiler. `build.sh` uses `/Applications/Xcode.app` even if `xcode-select` points at the Command Line Tools.
- **Rust** (stable, from [rustup.rs](https://rustup.rs)), for `neodexd`, `neodex-core` and `corelib`.
- **Zig 0.17.0**, only to build Ghostty's engine. Ghostty 1.4.0 needs exactly this version.
- **git**, to fetch Ghostty.
- About 2 GB of disk for Ghostty's build and Rust's `target` folders.

These are optional:

- Get It Done, for the Tasks panel and tab. Without it, the panel says it can't find the list.
- Claude Code, signed in, for the Claude usage panel.

## Installing

### Homebrew

```bash
brew install --cask revax-2007/neodex/neodex
```

This installs the prebuilt app from the latest [GitHub release](https://github.com/ReVax-2007/neodex/releases) into `/Applications/neoDEX.app` and links the `neodex`, `neo` and `neodexd` commands into Homebrew's `bin`. It needs an Apple silicon Mac with macOS 13 or newer; no Xcode, Rust or Zig.

The app is signed ad hoc, not notarized by Apple, so the cask removes macOS's download quarantine flag from it after installing. Without that, Gatekeeper refuses to open it.

To update:

```bash
brew upgrade --cask neodex
```

Then stop the old background service once, so the new one starts. This ends all shells (their workspaces stay saved):

```bash
neodexd stop
```

The tap lives in [ReVax-2007/homebrew-neodex](https://github.com/ReVax-2007/homebrew-neodex).

### One command (from source)

From the repository root:

```bash
./install.sh
```

It goes through these steps, and asks before installing or downloading anything:

1. **This Mac:** checks it's an Apple silicon Mac with macOS 13 or newer.
2. **Xcode:** if it's missing, offers to open its App Store page (Xcode can't be installed from a script), then stops until you've installed it. If Xcode hasn't finished its first-launch setup, offers to run it (`sudo xcodebuild -runFirstLaunch`, which asks for your password). If the Metal shader compiler is missing, offers to download it (about 700 MB).
3. **Rust:** if `cargo` is missing, offers to install it with rustup into `~/.cargo` and `~/.rustup`. Your shell's config files aren't changed; `install.sh` and `build.sh` find cargo there by themselves.
4. **Ghostty's engine,** the first time only:
   - offers to download Ghostty 1.4.0's source into `vendor/ghostty` (about 50 MB);
   - offers to download Zig 0.17.0 into `vendor/zig` (about 55 MB), checking it against the checksum ziglang.org publishes;
   - builds `GhosttyKit.xcframework`, which takes several minutes.
5. **neoDEX:** builds it and copies it to `/Applications/neoDEX.app`.
6. **`neodex`, `neo` and `neodexd` commands:** offers to link them into `~/.local/bin`, so you can open neoDEX in a folder and manage workspaces from any terminal.

If you say no to something it needs, it stops and says what's missing. Nothing is half-installed; run it again when you're ready.

To answer yes to every question without being asked:

```bash
./install.sh -y
```

To update later, pull the changes, quit neoDEX (⌘Q), and run `./install.sh` again. It skips what's already done and only rebuilds neoDEX. Your shells survive the update, because they live in `neodexd`.

A `neodexd` that is already running keeps its old version until it's stopped. After an update that changes `neodexd`, stop it once. This ends all shells (their workspaces stay saved):

```bash
/Applications/neoDEX.app/Contents/MacOS/neodexd stop
```

The app is signed ad hoc, not with an Apple Developer ID. On another Mac, Gatekeeper blocks it the first time: right-click the app and choose **Open**.

### Building without installing

Once `install.sh` has built Ghostty's engine, `build.sh` builds neoDEX on its own:

| Command | Does |
|---|---|
| `./build.sh` | Builds `build/neoDEX.app` |
| `./build.sh debug` | The same with a debug build of the Swift app, which compiles faster |
| `./build.sh run` | Builds it and opens it from `build/` |
| `./build.sh install` | Builds it and copies it to `/Applications/neoDEX.app` (it stops if neoDEX is running from there) |

Each build:

1. builds `neodexd` in release mode;
2. builds `corelib` for macOS 13;
3. builds the Swift app;
4. assembles `build/neoDEX.app`, with `neodexd` inside it, and signs it ad hoc so it runs on this Mac.

Always build with `build.sh`. A plain `swift build` in `app/` fails to link when `corelib` has changed, because `corelib` has to be rebuilt first.

### Doing it by hand

These are the steps `install.sh` runs, if you'd rather run them yourself. Run them from the repository root.

```bash
git clone --depth 1 --branch v1.4.0 https://github.com/ghostty-org/ghostty vendor/ghostty
```

Download Zig 0.17.0 for macOS (aarch64) from [ziglang.org/download](https://ziglang.org/download/) and unpack it so the `zig` binary is at `vendor/zig/zig`. Then install Xcode's Metal compiler, if `xcrun metal --version` fails:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -downloadComponent MetalToolchain
```

Build Ghostty's engine:

```bash
cd vendor/ghostty && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer PATH="$PWD/../zig:$PATH" zig build -Demit-xcframework=true -Demit-macos-app=false -Dxcframework-target=native -Doptimize=ReleaseFast
```

Then build and install neoDEX:

```bash
./build.sh install
```

## Running

The installed app:

```bash
open -a neoDEX
```

The build in the repo:

```bash
./build.sh run
```

Or double-click it in Finder, or open it from Spotlight, Launchpad or the Dock once it's in Applications.

On launch, the app:

1. Connects to `neodexd`, or starts it if it isn't running.
2. Opens the last workspace this window showed (`main` the first time):
   - if it's running, the app shows it;
   - if it's saved but not running (after a reboot or `neodexd kill`), the app brings it back;
   - if it doesn't exist, the app creates it with one shell in your home folder.
3. Starts the approvals listener on 127.0.0.1:47821. If neoDEX Legacy is open, it already holds that port, and requests go there instead. neoDEX tries again every 30 seconds and takes the port once it's free.

To open a particular workspace for one run, without changing which one the window remembers:

```bash
NEODEX_WORKSPACE=api build/neoDEX.app/Contents/MacOS/NeoDEX
```

## Using it

### The window

- **Header:**
  - the folder of the focused pane;
  - **SESSION** with the current workspace's name, which opens the session manager;
  - **TERMINAL ONLY**, which hides the panels;
  - **THEME**, a menu with every theme.
- **Left column:** the System panel.
- **Middle:**
  - the tab strip: terminal tabs, open files, **TASKS** and **+**;
  - the terminals;
  - the Filesystem panel below them.
- **Right column:** Network status, Network traffic, Commands, Tasks, Claude usage and This Mac.

⌘B or **TERMINAL ONLY** hides both columns and the Filesystem panel, and the setting is remembered. ⌃⌘F toggles full screen.

### Keyboard

**Terminals and panes**

| Keys | Action |
|---|---|
| ⌘T | New tab, in the focused pane's folder |
| ⌘D | Split right |
| ⇧⌘D | Split down |
| ⌥⌘F | New floating pane |
| ⇧⌘F | Show or hide floating panes |
| ⇧⌘K | Pick an SSH host (shows which answer) and connect in a new tab |
| ⌥⌘K | Pick an SSH host and browse its files |
| ⌥⌘B | Broadcast a command to several panes |
| ⌥⌘I | Type in every pane of this tab at once, until you press it again |
| ⌘F | Find in the pane's scrollback (or in the open file) |
| ⌘G / ⇧⌘G | Next / previous match |
| ⌘] / ⌘[ | Next / previous pane |
| ⇧⌘↩ | Zoom the pane to fill its tab, or put it back |
| ⌘W | Close the pane (ends its shell; asks first if a program is running in it), or close the open file |
| ⌘1 – ⌘9 | Go to tab 1–9 |
| ⌘C / ⌘V | Copy / paste |
| ⌘= / ⌘- / ⌘0 | Bigger / smaller / default text |

**Window and tools**

| Keys | Action |
|---|---|
| ⇧⌘P | Command palette |
| ⇧⌘S | Session manager |
| ⌘B | Terminal only: hide or show the panels |
| ⌃⌘F | Full screen |
| ⌘S | Save the open file (or the task being edited in TASKS) |
| ⌘H | Hide neoDEX |
| ⌘M | Minimize |
| ⌘Q | Quit. Shells keep running. Asks first if a file has unsaved changes |

Terminal keys are Ghostty's keybindings, handled by neoDEX. Ghostty's other bindings work too, and you can change them in `engine.conf`; see [Configuration](#configuration).

### Tabs, splits and floating panes

- **Opening:** ⌘T opens a tab, and ⌘D or ⇧⌘D splits the focused pane. The new shell starts in the focused pane's folder.
- **Closing:** a tab's **×** closes the whole tab and ends its shells, asking first if a program is still running. ⌘W does the same for one pane. Typing `exit` in a shell closes its pane. When the last pane of a workspace exits, the workspace ends and its saved copy is deleted, because you closed it.
- **Naming and colouring:** right-click a tab for **Rename…** and a colour, or use the palette. A name you give stays; without one, the tab shows its folder or program. Names and colours are saved with the workspace.
- **Reordering:** drag a tab along the strip, or use the right-click menu.
- **Bell:** a tab whose program rings the bell while you're looking at another one gets a bell mark until you open it.
- **Typing in all panes:** ⌥⌘I sends every key and paste to all the tab's visible panes. A bright border and a banner stay up while it's on. ⌘ shortcuts and keys that act on neoDEX itself (splitting, scrolling) aren't repeated. A pane you split off while it's on joins in; closing down to one pane turns it off.
- **Finding text:** ⌘F searches the focused pane's scrollback, with the number of matches; ↩ or ⌘G goes to the next, esc closes it.
- **Accents and input methods:** dead keys (⌥E then E for é), the accent and emoji pickers, dictation, and Japanese, Chinese and Korean input methods all type into the terminal.
- **Resizing:** drag the divider between split panes. The sizes are saved to the workspace and come back after switching sessions or relaunching.
- **Zooming:** ⇧⌘↩ makes the focused pane fill its tab; the others keep running behind it and the tab shows a zoom mark. Press it again, go to another pane or split to bring them back.
- **Floating panes:** they sit over the tiled panes, with an accent-coloured border. Drag the bar along the top to move one, and its edges or corners to resize it; the place is saved, in percent of the tab. ⇧⌘F hides them all without ending them.

### Command palette (⇧⌘P)

With nothing typed, the palette shows everything under headings (Panes and window, Tools, SSH hosts, Command forms, Tabs, Commands, Folders, Open in, Themes); scroll or use ↑ ↓ to move through it. Type to search all of it, ↩ to run and esc to close. The palette lists:

- **Actions:** new tab, split, close pane, next or previous pane, find, floating panes, terminal only, full screen, show tasks, sessions.
- **Tools:** pick an SSH host, browse or edit files over SSH, broadcast a command, type in all panes, output highlighting on or off, editing the highlighting rules and command forms, and backing up or restoring your settings.
- **Tabs:** "Go to tab 3: …", and rename, move or colour the current one.
- **Themes:** "Theme: Nord".
- **Commands:** your saved commands, aliases and most-used commands ("Run: …"), which run in the focused pane.
- **Folders:** pinned and frequent folders. "cd …" runs in the focused pane, and "New tab in …" opens a tab there.
- **Apps:** "Open ~/code in Visual Studio Code", and the same for the other apps you have.
- **SSH:** "SSH: web" for each host, "Browse files on web" and "Edit a file on web…". See [SSH, broadcast, forms and highlighting](#ssh-broadcast-forms-and-highlighting).
- **Forms:** "Form: Find files by name" and the other command forms.
- **Output highlighting:** turn it on or off, and edit its rules.

### SSH, broadcast, forms and highlighting

These tools came from [Ashy Terminal](https://github.com/big-comm/ashyterm).

**SSH hosts.** The palette lists every host in `~/.ssh/config` (and files it `Include`s; wildcard patterns are skipped) as "SSH: NAME", plus hosts you've connected to by hand. Choosing one opens a new tab that runs `ssh NAME`; when ssh ends, the tab is a local shell again. Each shows its address and port, and the comment after its `Host` line as a tag (`Host prox1 # PROXMOX` → `[PROXMOX]`).

⇧⌘K (Shell → Connect to SSH Host…) opens a host picker: your ssh config hosts, the online machines on your Tailscale network (if Tailscale is installed), and hosts you've typed before. It checks every host's port at once, giving each a second, like `nc -z -w 1`: a green dot answers, a red one doesn't, and when the checks finish the ones that answer move to the top. Type to filter, or type `host`, `user@host` or `user@host:port` to connect somewhere not in the list.

**Editing a file over SSH.** "Edit a file on HOST…" (or "Edit a file over SSH…" with `host:/path`, or `host:2222:/path` for another port) copies the file here with `scp`, opens it in a file tab labelled with the host, and copies it back each time you save (⌘S). If the upload fails, the tab stays marked unsaved and says why; ⌘S tries again. If the file changed on the host since you opened it, neoDEX asks before replacing it. It uses your ssh config, keys and agent. A host that asks for a password can't be used this way, because there's no terminal to type it in.

**Browsing a host's files.** ⌥⌘K (Shell → Browse Files on SSH Host…) picks a host and shows its files in the panel under the terminal, starting in your home folder there; **Close** brings this Mac's files back.

- Click a folder to open it, or a file (up to 2 MB) to edit it as above. Click the path to go somewhere else.
- **Upload:** drop files or folders from Finder on the list, or use **Upload…**. It asks before replacing anything.
- **Download:** right-click a file or folder. It goes to your Downloads folder, under a new name if that one is taken.
- **Right-click** also has **Copy Path**, **Rename…** (never onto a file that's there) and **Delete…** (files and empty folders; there's no Trash on a host).

Transfers are listed on the left, each with **Cancel**; three run at a time. If part of a folder can't be read, the rest is kept and the transfer says so. As with editing, the host must let you in with a key. Each step makes its own connection with `sftp` or `scp`; `ControlMaster auto` and `ControlPersist` in your ssh config make them reuse one, which is faster.

**Broadcast.** ⌥⌘B (Shell → Broadcast to Panes…) asks for a command and lists every pane with a checkbox. The command is typed into each ticked pane, replacing anything already typed at its prompt. "Press Return after it" runs it; untick it to only type it.

**Command forms.** "Form: …" in the palette opens a small form; filling it in builds a command and types it into the focused pane, where you check it and press Return. Built-in forms cover finding files and text, tar and zip, disk usage, ports, scp, rsync, ssh port forwarding, logs, git and docker. Add your own in `~/.config/neodex/forms.toml` (the palette's "Edit command forms" creates it with an example):

```toml
[[form]]
name = "Restart a service on a host"
command = "ssh {Host} sudo systemctl restart {Service}[ && journalctl -u {Unit to show} -n 20]"
```

In a command, `{Label}` or `{Label=default}` is a field, and its value is shell-quoted (a leading `~/` stays unquoted so the shell expands it). A part in `[ … ]` is left out when a field inside it is empty.

**Output highlighting.** Off until you turn it on in the palette ("Output highlighting: turn on") or with `neodexd highlight on`. It colours errors and failures red, warnings yellow, ok/success green, URLs blue, UUIDs magenta and IP and MAC addresses cyan, plus ping times, `git status` lines and systemctl or docker states. It works in every pane, including over ssh, with no change to your shell's config. It's done by the `neodexd attach-pane` relay each pane runs through, so it only touches plain text a program left in the default colour, never escape sequences, and nothing while a full-screen program (vim, htop) is open. Turning it on or off applies to open panes within half a second.

Your own rules go in `~/.config/neodex/highlight.toml`, before the built-in ones ("Edit output highlighting rules" creates it). They're read when a pane opens:

```toml
builtin = true                    # false: only your rules
[[rule]]
pattern = '\bprod-[a-z0-9-]+'    # a regular expression
color = "magenta"                 # black red green yellow blue magenta cyan white, or bright-…
command = "kubectl"               # only in this program's output (or a list of names); leave out for all
```

A few built-in rules are for one program too: pod states in `kubectl`, container states in `docker`, and nearly full disks in `df`. The name is the program's own, so a script run by Node or Python counts as `node` or `python3`.

`neodexd highlight` reports any rule that doesn't load. Rules match English output, so a program that prints in another language gets fewer colours.

### System panel (left)

- **Clock** with date, uptime, OS, and battery or power state.
- **Mac details:** manufacturer, model and chassis.
- **CPU:** live graphs per core group, temperature, P- and E-core counts, and the task count.
- **Memory:** a grid showing how full it is, plus swap.
- **Battery:** charge, time left, health, cycle count, temperature, power draw, capacity and adapter.
- **Top processes:**
  - sort by CPU or MEM;
  - filter by name;
  - click a process for **Quit**, **Force Quit…** (which asks first) and **Copy PID**.

### Filesystem panel (bottom)

It follows the focused pane: when you `cd` in the shell, the panel moves with you.

- **Places:**
  - **Pinned** folders;
  - **Frequent** folders, the ones you visit most.
- **Using the listing:**
  - Click a folder to `cd` there in the focused pane.
  - Click a file to open it in a file tab.
  - Drag a file onto a terminal to type its path.
- **Right-click a folder** for **Go Here in the Terminal**, **New Tab Here**, **Pin to Places** (or **Unpin**), **Copy Path**, and **Open in** Finder and the other apps you have (VS Code, JetBrains IDEs, Git clients, other terminals).
- **Toolbar:**
  - **Show dotfiles**;
  - grid or list view;
  - **Pin** the current folder;
  - **Open in…**.
- **Footer:** how full the disk holding this folder is.

### File tabs

Clicking a file opens it in a tab next to the terminal tabs.

- **Text and code** opens in an editor:
  - code is coloured by its syntax, in the theme's colours (Swift, Rust, Go, Zig, C and C++, JavaScript and TypeScript, Java, Kotlin and C#, Python, Ruby, shell, CSS, SQL, JSON, TOML, YAML and other config files, HTML and XML, and markdown source);
  - ⌘S saves, and an unsaved file shows a dot on its tab;
  - if another program changed the file since you opened it, ⌘S asks before replacing those changes, and a tab with no edits picks them up when you switch back to it;
  - ⌘F finds;
  - undo and redo work as usual.
- **Markdown** is shown rendered. **Edit** switches to the source, and **Preview** goes back.
- **Images** are shown.

Text files over 5 MB and other files over 40 MB aren't opened, and text over about 1 MB opens without colouring, so typing stays quick. Closing a tab with unsaved changes (⌘W or its **×**) asks whether to save, and quitting asks too. Click a terminal tab to go back to the terminal.

### Right column

- **Network status:** online or offline, local IPv4, ping to 1.1.1.1, public IP and DNS servers.
- **Network traffic:** a live down and up graph, current rates and totals.
- **Commands** has three tabs:
  - **SAVED:** commands you starred;
  - **ALIASES:** your shell's aliases;
  - **MOST USED:** from your shell history.

  Click a command to run it in the focused pane, ⌥-click to type it without running, and click ☆ to save it. Use the filter box to search.
- **Tasks:**
  - open tasks from Get It Done, due ones first;
  - type in the box and press ↩ to add a task due today;
  - tick one to complete it.
- **Claude usage:** your Claude plan's limits and when they reset, read with the token Claude Code keeps in your Keychain. neoDEX never refreshes or stores that token.
- **This Mac:** user and host, macOS version, chip, memory, uptime, shell and more.

### TASKS tab

**TASKS**, after the terminal tabs, opens your whole Get It Done list. A badge on the tab shows how many tasks are overdue.

- **Filters:** Open, Due today, Overdue, Done and All, plus `#tag` and `@context` chips.
- **Search** by text.
- **Detail editor:** title, notes, priority and due date.

When no text field has the keyboard, Get It Done's keys work:

| Key | Action |
|---|---|
| j / k or ↓ / ↑ | Move |
| space | Complete or reopen |
| a or n | Add |
| e or ↩ | Edit |
| p | Change priority |
| d | Delete |
| u | Undo the delete |
| / | Search |
| esc | Clear the search or filter, then the selection |
| ⌘S | Save the task being edited |

Tasks live in Get It Done's own database, so changes show in Get It Done, and in neoDEX Legacy, within a couple of seconds.

### Themes

Pick a theme from **THEME** in the header or from the palette. It recolours the panels and the terminals.

- **neoDEX:** Tron, Amber, Ghost, Phosphor, Crimson, Synth, Paper (light).
- **Dark:** Dracula, Nord, Catppuccin Mocha, Tokyo Night, Gruvbox Dark, One Dark, Solarized Dark, Rosé Pine, Monokai Pro, iTerm2 Default.
- **Light:** Catppuccin Latte, Solarized Light, GitHub Light, Gruvbox Light.

The terminal colours match Ghostty's and iTerm2's versions of each scheme.

## Workspaces and sessions

A **workspace** is a named set of tabs, with their splits, floating panes, folders and commands. `neodexd` keeps every workspace you start, whether or not a window shows it.

| State | Meaning |
|---|---|
| **live** (green dot) | Its shells are running in `neodexd`. |
| **saved** | Its shells aren't running, but its layout is saved. Opening it starts a new shell in each pane's last folder, running that pane's command again. |

Live workspaces are saved every 10 seconds and when `neodexd` stops. That's what lets them come back after a reboot.

### Session manager (⇧⌘S)

Open it with ⇧⌘S, the **SESSION** button in the header, or "Sessions" in the palette. It lists every workspace:

- the current one first, marked **THIS WINDOW**;
- then live ones;
- then saved ones.

Each row shows how many tabs and panes it has, and says "open elsewhere" if another window shows it.

| To | Do |
|---|---|
| Switch this window to a workspace | Click it, or choose it with ↑ ↓ and press ↩. The workspace you leave keeps running. |
| Start a new workspace | Type a name that doesn't exist yet and press ↩. It starts with one shell in your home folder. |
| Rename one | Click **Rename**, type the new name, and press ↩. |
| Stop a workspace's shells but keep it | **End shells** (live workspaces other than this one). It asks first. |
| Delete a saved workspace | **Forget** (saved workspaces other than this one). It asks first. |
| Close the manager | esc |

Workspace names can use letters, digits, `.`, `_` and `-`, up to 64 characters, and can't start with `.`.

The window remembers the last workspace it showed and opens it next time.

## Layout files

A layout file describes a workspace in TOML, like Zellij's KDL layouts. Start one with:

```bash
neodexd new api --layout ~/.config/neodex/layouts/api.toml
```

Then switch to it in the session manager.

```toml
cwd = "~/code/api"          # default folder for every pane

[[tabs]]
name = "dev"
direction = "right"         # children side by side ("down": stacked)

  [[tabs.panes]]
  run = "npm run dev"       # command to run in the pane's shell
  size = 60                 # percent of the parent split

  [[tabs.panes]]
  direction = "down"        # a nested split
    [[tabs.panes.panes]]
    run = "git status"
    [[tabs.panes.panes]]
    cwd = "~/code/api/tests"

  [[tabs.floating]]
  run = "htop"
  x = 60                    # percent from the left / top of the tab
  y = 10
  width = 35
  height = 50

[[tabs]]
name = "logs"
  [[tabs.panes]]
  run = "tail -f log/development.log"
```

| Key | Where | Meaning |
|---|---|---|
| `cwd` | top level, tab, pane, floating | Folder. `~` is your home folder. A relative path is taken from the folder of what it's in: a pane's from its tab (or split), a tab's from the top-level `cwd`, and that one from where you ran `neodexd new`. |
| `name` | tab | The tab's title. |
| `color` | tab | `red`, `orange`, `yellow`, `green`, `blue`, `purple` or `gray`. |
| `direction` | tab, pane | `"right"` (side by side) or `"down"` (stacked), for its `panes`. |
| `panes` | tab, pane | The children of a split. A pane without `panes` is a terminal, and so is a tab without them. |
| `size` | pane | Percent of its parent split. Panes without a size share what's left equally. |
| `run` | tab, pane, floating | A command run in the pane's shell when it starts, and again when the workspace is brought back. At most 1000 characters; put more in a script. |
| `floating` | tab | Floating panes, with `x`, `y`, `width` and `height` in percent of the tab. |

Check a layout without starting it:

```bash
neodexd layout-check ~/.config/neodex/layouts/api.toml
```

## The `neodex` command

```
neodex [DIR]                        open neoDEX with a tab in DIR (default: this folder)
```

`neo` is the same command. If neoDEX is already open, the tab is added to it. Dropping a folder on neoDEX's Dock icon does the same. Homebrew and `install.sh` put `neodex` on your PATH; it's `neoDEX.app/Contents/Resources/neodex` if you want to link it yourself.

## The `neodexd` command

`neodexd` is also a command-line tool for your workspaces. It starts the background service when it needs to.

```
neodexd ls                          workspaces, running and saved
neodexd new NAME [--layout FILE] [--cwd DIR]
                                    start a workspace (from a layout file)
neodexd attach NAME                 this terminal shows the workspace's first pane
neodexd attach-pane ID              this terminal shows pane ID (the app uses this)
neodexd kill NAME                   end its shells; it stays saved
neodexd resurrect NAME              bring a saved workspace back
neodexd forget NAME                 delete a saved workspace
neodexd rename NAME NEW
neodexd layout-check FILE           check a layout file
neodexd highlight [on|off]          colour IPs, URLs, errors… in pane output
neodexd serve                       run the daemon (started for you when needed)
neodexd stop                        save everything, end every shell, stop the daemon
```

For example, to list workspaces, start one in a folder, and show it in the current terminal:

```bash
neodexd ls
```

```bash
neodexd new scratch --cwd ~/Desktop
```

```bash
neodexd attach scratch
```

`attach` shows a workspace's shell in any terminal (Terminal.app, iTerm2, or over ssh), not only in neoDEX.

## Configuration

### `~/.config/neodex/config.toml`

This is the same file neoDEX Legacy uses (see [legacy/docs/configuration.md](legacy/docs/configuration.md)). The native app reads these top-level keys when it starts:

```toml
theme = "nord"                 # a theme id or name; else the last one picked in the menu
font-family = "JetBrains Mono" # terminal font (default: SF Mono)
font-size = 14                 # terminal font size in points (default: 13)
background-opacity = 0.9       # terminal background, 0.2–1
hide-panels = ["claude", "this-mac"]
# panels: battery, processes, network, commands, tasks, claude, this-mac
```

Other keys and tables (`[keybindings]`, `[profiles…]` and the rest) belong to the legacy app, and the native app ignores them for now. If `theme` names a theme the native app doesn't have, the header says so and the default theme is used.

Restart neoDEX after editing the file.

### Ghostty engine settings

Anything Ghostty's engine understands can go in `~/Library/Application Support/neoDEX/engine.conf`, in [Ghostty's config format](https://ghostty.org/docs/config). It's applied after neoDEX's own settings, so it wins over them. For example:

```
cursor-style = bar
scrollback-limit = 50000000
keybind = cmd+k=clear_screen
font-thicken = true
```

### Remembered by the app

The app also remembers these between launches, in its own preferences (`com.neodex.native`):

- the theme picked in the menu;
- the last workspace;
- terminal only;
- the process sort;
- the Filesystem view and dotfiles setting;
- pinned folders;
- saved commands;
- SSH hosts you typed.

### Backing up your settings

"Back up settings (encrypted)…" in the palette saves the list above (except the last workspace) and the `.toml` files in `~/.config/neodex` to one file, encrypted (AES-256-GCM) with a passphrase you choose. "Restore settings from a backup…" puts them back, on this Mac or another, and reopens neoDEX; your shells keep running. A `.toml` file it replaces is kept beside it as `NAME.before-restore` (then `-2`, `-3`…). There's no way to open a backup without its passphrase. Workspaces and `engine.conf` aren't in it.

## Claude Code and Codex approvals

When Claude Code or Codex asks for permission, neoDEX can show the request as a popup over the window:

- **⌘↩** allows it.
- **esc** denies it.

For half a second after a popup appears, keys are ignored, so a keystroke you were already typing can't answer it. If you answer in the agent's own terminal instead, the popup closes. If neoDEX isn't running, the agent asks in its terminal as usual.

To turn it on, add a `PermissionRequest` hook to `~/.claude/settings.json` (and to `~/.codex/hooks.json` for Codex) that posts to `http://127.0.0.1:47821/hooks/claude/permission` (or `/hooks/codex/permission`). The exact JSON is in [legacy/docs/integrations.md](legacy/docs/integrations.md#claude-code-and-codex-permission-popup).

Only one neoDEX can listen on port 47821. If neoDEX Legacy is running, it gets the requests. Once it quits, neoDEX picks the port up within 30 seconds.

## Files it reads and writes

| Path | What |
|---|---|
| `~/Library/Application Support/neoDEX/neodexd.sock` | The socket the app and `neodexd` commands talk over. The folder is readable only by you. |
| `~/Library/Application Support/neoDEX/workspaces/*.json` | Saved workspaces. |
| `~/Library/Application Support/neoDEX/engine.conf` | Your Ghostty engine settings (optional, yours to write). |
| `~/.config/neodex/config.toml` | Shared config file (written only when you restore a backup). |
| `~/.config/neodex/highlight.toml`, `forms.toml` | Your highlighting rules and command forms (created when you choose to edit them). |
| `~/Downloads` | Files you download from an SSH host. |
| `~/Library/Application Support/com.bushidodojosoftware.get_it_done/tasks.db` | Get It Done's tasks (written when you change tasks). |
| `~/Library/Preferences/com.neodex.native.plist` | The app's remembered settings. |
| Your shell history and aliases | Read for the Commands panel. |
| Files you open in file tabs | Read, and written only when you save. |

### Network

Most of what neoDEX shows is read on your Mac. It contacts:

- **Cloudflare**, to look up your public IP;
- **1.1.1.1**, for a TCP ping;
- **api.anthropic.com**, for Claude usage;
- **your SSH hosts**, when you connect, browse or edit on one, or open the host picker (it checks their ports).

The approvals listener only accepts connections from your own Mac.

## Environment variables

| Variable | Effect |
|---|---|
| `NEODEX_WORKSPACE=NAME` | Open this workspace for this run, and don't change the one the window remembers. |
| `NEODEXD_DIR=DIR` | Where `neodexd` keeps its socket and saved workspaces (default `~/Library/Application Support/neoDEX`). A different folder gives you a separate, throwaway set of workspaces. |
| `NEODEXD_BIN=PATH` | Which `neodexd` the app runs (default: the one inside the app). |
| `NEODEX_APPROVAL_PORT=PORT` | Listen for approvals on another port (default 47821). |

## Troubleshooting

**`Ghostty's engine isn't built yet`**
`build.sh` can't find `vendor/ghostty/macos/GhosttyKit.xcframework`. Run `./install.sh`, which builds it.

**`xcode-select: error: tool 'xcodebuild' requires Xcode`**
Your active developer folder is the Command Line Tools. `install.sh` and `build.sh` already use Xcode's folder; for your own commands, put `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` in front.

**Ghostty's build fails with Zig errors**
Check that `vendor/zig/zig version` prints `0.17.0`, and that `xcrun metal --version` works (`install.sh` offers to download the Metal compiler).

**Linker errors about `neodex_…` symbols**
Run `./build.sh`, not `swift build`, so `corelib` is rebuilt first.

**The window shows an error about the background service, or new features don't work after an update**
An older `neodexd` is still running. Stop it, which ends every shell, then reopen neoDEX:

```bash
build/neoDEX.app/Contents/MacOS/neodexd stop
```

**Approval popups don't appear**
Check that the hook is in `~/.claude/settings.json`, and that nothing else (neoDEX Legacy, for example) holds the port:

```bash
lsof -iTCP:47821 -sTCP:LISTEN
```

**The Tasks panel says it can't find the list**
Get It Done hasn't created its database yet. Open Get It Done once.

**Claude usage says it's rate limited or signed out**
The panel tries again on its own. If you're signed out, sign in to Claude Code in a terminal.

**A full-screen program (vim, htop) looks blank after reopening**
It comes back when it redraws, which usually happens straight away. Press a key, or resize the window. See [Status and known limits](#status-and-known-limits).

**macOS says the app is damaged or can't be opened**
It isn't signed with a Developer ID. Right-click it and choose **Open**, or rebuild it on this Mac.

**Seeing the app's log**
Run the app from a terminal, and its log lines print there:

```bash
build/neoDEX.app/Contents/MacOS/NeoDEX
```

## Uninstalling

1. Stop the background service. This saves and ends every shell.

   ```bash
   build/neoDEX.app/Contents/MacOS/neodexd stop
   ```

2. Delete the app (and `/Applications/neoDEX.app` if you copied it there), and the `neodex`, `neo` and `neodexd` links in `~/.local/bin` if `install.sh` made them. If you installed it with Homebrew, run `brew uninstall --cask neodex` instead, or `brew uninstall --zap --cask neodex` to also delete the files in step 3.
3. Optionally, delete `~/Library/Application Support/neoDEX` (saved workspaces and `engine.conf`) and `~/Library/Preferences/com.neodex.native.plist`.

`~/.config/neodex/config.toml` is shared with neoDEX Legacy, so keep it if you use that app.

## Development

### The repository

```
.
├── build.sh              builds build/neoDEX.app; also install, run, debug
├── neodexd/              the background service and CLI (Rust)
│   └── src/  main.rs (CLI) · server.rs (PTYs, replay, saving) · client.rs (attach)
│             proto.rs (socket protocol) · layout.rs (workspaces, layout files) · paths.rs
├── core/                 the shared Rust core (also used by legacy/)
├── corelib/              C interface over core/ for Swift (Rust)
├── app/                  the app (Swift package, macOS 13+)
│   └── Sources/NeoDEX/
│       App.swift            app delegate: workspaces, tabs, menus, keys
│       MainWindow.swift     window, header, tab strip, columns
│       TabController.swift  splits and floating panes for one tab
│       PaneView.swift       one Ghostty surface
│       Ghostty.swift        engine setup, config, actions, clipboard
│       Daemon.swift         talks to neodexd
│       Layout.swift         the workspace model
│       SystemPanel.swift  RightColumn.swift  Files.swift  Stats.swift  SideModels.swift
│       FileViewer.swift  TasksView.swift  Palette.swift  Sessions.swift  Approvals.swift
│       Settings.swift  Theme.swift  Themes.swift (generated)  Panel.swift
├── app/Resources/        the app icon
├── tools/themes.py       makes Themes.swift from legacy/src/lib/themes.ts
├── vendor/               ghostty and zig (not in git)
├── legacy/               neoDEX Legacy, the Tauri app (see legacy/README.md)
└── .github/workflows/    CI: legacy UI tests, Rust tests
```

### Build and test

Debug build:

```bash
./build.sh debug
```

`neodexd` tests:

```bash
cd neodexd && cargo test
```

Shared core tests:

```bash
cd core && cargo test
```

Before a release, check that the built app opens and stays open:

```bash
tools/check-launch.sh
```

Lint the core:

```bash
cd core && cargo clippy -- -D warnings
```

Regenerate the theme list after changing `legacy/src/lib/themes.ts`:

```bash
python3 tools/themes.py
```

To try changes without touching your real shells, run the app against a throwaway `neodexd` folder and workspace, then stop that `neodexd` when you're done:

```bash
NEODEXD_DIR=/tmp/neodex-test NEODEX_WORKSPACE=test NEODEX_APPROVAL_PORT=47998 build/neoDEX.app/Contents/MacOS/NeoDEX
```

```bash
NEODEXD_DIR=/tmp/neodex-test build/neoDEX.app/Contents/MacOS/neodexd stop
```

### Adding something from the legacy app

The legacy app's logic lives in `core/` where possible. To use a piece of it here:

1. Expose it in `corelib/src/lib.rs` as a function that takes and returns JSON strings (freed with `neodex_string_free`).
2. Add its declaration to `app/Sources/CNeodexCore/neodex_core.h`, and call it from Swift through `Core` (in `Stats.swift`).

## Status and known limits

**Done**

- `neodexd`: sessions, replay, workspaces, layout files, saving and bringing back.
- Ghostty 1.4.0 built as `GhosttyKit.xcframework`.
- The app shell, tabs, splits (with saved sizes), floating panes and session manager.
- Every neoDEX panel: theme, System, right column, Filesystem, command palette, approvals, file viewer and TASKS.

**Not yet**

- The legacy app's keybindings table and profiles.
- The Finder service, "default terminal" and notifications.
- Several windows.

**Known limits**

- **Full-screen programs after reopening.** Replay sends the raw output again, so a full-screen program (vim, htop) appears once it redraws. `attach-pane` triggers a redraw with a resize. Keeping a screen per pane in `neodexd` would restore it exactly; that isn't done.
- **Updating with shells running.** `neodexd` keeps running, in its old version, through an app update. Until it restarts, what depends on it (tab colours, highlighting rules for one program) doesn't work. To restart it, quit neoDEX and run `neodexd stop`. That ends every shell; the workspace comes back when you open neoDEX.
- **Bringing a workspace back** runs each pane's command again in its folder. What the shell had in memory (unsaved history, variables, running programs) is gone, as with Zellij.
- **Config changes** need a restart. The legacy app picks them up as you save.

## License

neoDEX is source-available, not open source: you may use it and change it for yourself, but not redistribute or sell it. See [LICENSE](LICENSE). Third-party parts, such as Ghostty, keep their own licenses.
