# neoDEX Legacy

> **This is the legacy version of neoDEX**, kept so it can still be built and run. The current app is the native one at the [repository root](../README.md). Run every command below from this `legacy/` folder. It builds as **neoDEX Legacy**, so it can be installed next to the native neoDEX without replacing it.

A fullscreen sci-fi terminal and system monitor for macOS, in the spirit of [eDEX-UI](https://github.com/GitSquared/edex-ui) (archived in 2021). Rust and Tauri instead of Electron: a ~10 MB app that reads its stats in-process.

The shell sits in the middle with tabs and splits. Around it:

- **System:** clock, uptime, CPU graphs, temperature, memory, swap, top processes.
- **Battery:** charge, time left, health, cycles, power draw, plus Bluetooth accessories.
- **Network:** IP, ping, public IP, DNS, traffic.
- **Tasks:** your [Get It Done](~/Desktop/To-Do-Manager) list.
- **Claude usage:** your Claude plan limits.
- **This Mac:** a neofetch-style summary.
- **Files:** pinned and frequent folders, with a file viewer and editor.

```
┌ System ─────┐┌ tabs · splits ─────────────────────┐┌ Network ────┐
│ Battery     ││ shell                              ││ Tasks       │
│ Processes   │├ Files: places · grid · disk ───────┤│ Claude      │
└─────────────┘└────────────────────────────────────┘└ This Mac ───┘
```

## Requirements

- macOS on Apple silicon (Intel should work but isn't tested)
- [Rust](https://rustup.rs) and Node.js 20.19 or newer (for Vite 8) to build it

## Install

From the repository root:

```bash
cd legacy
```

```bash
npm install
```

```bash
npm run build:app
```

```bash
npm run install:cli
```

`build:app` produces `src-tauri/target/release/bundle/macos/neoDEX Legacy.app`, which `neo` runs from there. You can also open it directly:

```bash
open "src-tauri/target/release/bundle/macos/neoDEX Legacy.app"
```

`npm run install:app` builds it and also copies it to `/Applications/neoDEX Legacy.app`, so opening it from Launchpad, Spotlight or the Dock runs the same version as `neo`. Run it again after pulling changes, or the copy in Applications stays on the old version. `npm run build:dmg` makes a DMG to install it on another Mac. `neo` uses the repo's build if there is one, otherwise `/Applications/neoDEX Legacy.app`.

To remove it later: delete `/Applications/neoDEX Legacy.app`, the `neo` and `neodex` links in `~/.local/bin`, and the `_neodex` completion link that `install:cli` reported.

The build isn't signed with an Apple Developer ID, so on another Mac Gatekeeper blocks it the first time; right-click the app and choose Open.

`install:cli` sets up the commands:

- It links `neodex` and its short name `neo` into `~/.local/bin`, which must be on your `PATH`.
- It installs zsh tab completion for both names: in oh-my-zsh's `custom/completions` if you use oh-my-zsh, otherwise in Homebrew's `site-functions`.
- Open a new shell, or run `exec zsh`, to load the completion.

## Use

```bash
neo                 # open neoDEX here (or a new tab here, if it's already open)
neo ~/code/api      # open it in another folder
neo help            # every command, flag and environment variable
```

Typing `exit` in the last shell quits neoDEX. Inside neoDEX the same command controls the app, which is handy in scripts and for AI agents:

```bash
neo split -d down -- npm run dev     # split this pane and run the dev server below
neo capture -t 3 -n 50 | grep error  # read the last 50 lines of pane 3
neo notify "deploy finished"         # flag this tab and bounce the Dock icon
```

See [docs/cli.md](docs/cli.md) for every command.

## Keyboard

| Keys | Action |
|---|---|
| ⌘N | New window |
| ⌘T | New tab |
| ⌘D / ⇧⌘D | Split right / down |
| ⌘W | Close pane (the tab closes with its last pane). Asks first if a program is still running |
| ⇧⌘↩ | Zoom: the focused pane fills the tab, or goes back |
| ⌘K | Clear the screen and scrollback |
| ⇧⌘A | Copy the last command's output (needs shell integration) |
| ⌘1 – ⌘9 | Go to tab (⌘9 is the last tab) |
| ⌘] / ⌘[ | Next / previous pane |
| ⌥⌘ arrows | Go to the pane on that side |
| ⌃⌘ arrows | Move the divider next to the focused pane |
| ⌃⌘0 | Equalize the panes in the tab |
| ⌥⌘I | Broadcast: what you type goes to every pane in the tab (red dashed edge), or stop |
| ⇧⌘T | Reopen the last closed pane or tab, in its folder |
| ⇧⌘] / ⇧⌘[ | Next / previous tab |
| ⇧⌘P | Command palette: actions, tabs, themes, folders, open in app |
| ⌘F, ⌘G / ⇧⌘G | Find in the pane's scrollback, next / previous match |
| ⌘↑ / ⌘↓ | Jump to the previous / next prompt (needs shell integration) |
| ⌘= / ⌘- / ⌘0 | Bigger / smaller / default terminal text |
| ⌘-click | Open a link, or a file path (`src/app.ts:42` opens at line 42; folders open in Finder) |
| ⌘S | Save the file in the current file tab |
| ⌘B | Terminal only: hide every panel, or bring them back |
| ⌃⌘F | Toggle fullscreen |
| ⌘Q | Quit (asks first if a file has unsaved edits) |

Every shortcut above (except ⌘1–⌘9 and ⌃⌘F) can be changed in the config file's `[keybindings]`; see [docs/configuration.md](docs/configuration.md#keybindings).

In the Tasks tab, Get It Done's keys work: `j` `k` move, `space` completes, `a` adds, `e` edits, `p` sets the priority, `d` deletes, `u` undoes the delete, `/` searches.

## Features

- **Windows:** ⌘N opens another window. Drag a tab along the strip to reorder it, or out of the window to give it a window of its own (also **Move Tab to New Window** in the Shell menu). Its shells keep running while it moves. Only the first window's tabs come back after a relaunch.
- **Tabs and splits:** drag the dividers between panes, and double-click a tab to rename it.
  - A tab's dot shows a spinner while a program runs.
  - It turns green when a long command finishes while you're looking elsewhere.
  - It turns red on a bell or a desktop notification, which Claude Code and other tools send.
  - Tabs, splits, folders and each pane's last 1000 lines of output come back after a relaunch.
- **Shell integration (zsh, bash, fish):** neoDEX loads a small hook without touching your dotfiles. It reports the folder instantly when you `cd` and marks each prompt and command. That gives ⌘↑ / ⌘↓ between prompts, a red mark beside commands that failed, and exact "finished" badges. Set `NEODEX_SHELL_INTEGRATION=0` to turn it off.
- **Files:** the grid follows the shell's folder.
  - Click a folder to `cd` into it. Click a file to open it in a tab: code gets an editor, markdown is rendered, images are previewed.
  - Drag a file onto the terminal to type its path.
- **Processes:** sort by CPU or memory, filter by name (`/`), and click a process to quit or force-quit it.
- **Places:** pinned folders and the folders you visit most. Right-click any folder to go there, open a tab there, pin it, copy its path, or open it in Finder, VS Code, a JetBrains IDE, a Git client or another terminal.
- **Tasks:** the same database as the Get It Done terminal app. Changes show in both apps within two seconds.
- **Claude Code and Codex:**
  - An approval popup for their permission requests: ⌘↩ allows, esc denies.
  - The Claude usage panel.
  - See [docs/integrations.md](docs/integrations.md).
- **Themes** (top right or the command palette):
  - neoDEX's own: Tron, Amber, Ghost, Phosphor, Crimson, Synth, Paper.
  - Dark: Dracula, Nord, Catppuccin Mocha, Tokyo Night, Gruvbox Dark, One Dark, Solarized Dark, Rosé Pine, Monokai Pro, iTerm2 Default.
  - Light: Catppuccin Latte, Solarized Light, GitHub Light, Gruvbox Light.
  - The classic schemes use the same terminal colours as Ghostty's and iTerm2's.
  - Any of Ghostty's 800+ themes, or your own Ghostty or `.itermcolors` file: type its name in the command palette, or set it in the config file.
- **Terminal only:** ⌘B (or the TERMINAL ONLY button at the top) hides the side and bottom panels so the terminal fills the window. It stays that way across launches. Single panels can be hidden from the palette or the config file.
- **Commands panel:** your saved commands, your shell's aliases, and the commands you run most (from your shell history). Click one to run it in the focused pane, ⌥-click to type it without running, ☆ to save it. The palette finds them too ("Run: …").
- **Nerd Font icons:** a symbols-only [Nerd Font](https://www.nerdfonts.com) is built in, so `lsd`, `eza`, starship and other tools show their icons whatever terminal font you use.
- **Terminal extras:**
  - Paste protection: pasting several lines into a shell that would run each one straight away asks first and shows what would run.
  - Emoji and other wide characters line up (Unicode 11 widths).
  - Pictures show in the terminal: `imgcat` (iTerm2 inline images) and Sixel.
  - A system-wide hotkey can show or hide neoDEX from any app (`toggle-hotkey`).
  - Clickable file paths and OSC 8 hyperlinks (`ls --hyperlink`, delta, compilers).
  - Tab titles follow what programs set (vim's file, ssh's host, your shell theme's title).
  - macOS notifications when a long command finishes or a program asks for attention while neoDEX is in the background. The pane's edge flashes on a bell.
  - Cursor style, scrollback size, copy-on-select and ⌥ as Alt are set in the config file.
- **macOS:**
  - Finder: right-click a folder › Services › **New neoDEX Tab Here**.
  - `.command` and `.sh` files, and `ssh://` links, open in a new tab once neoDEX is the default terminal (**neoDEX › Make neoDEX the Default Terminal**).
  - **Secure Keyboard Entry** (neoDEX menu): while it's on and neoDEX is in front, other apps can't read what you type.
- **tmux:** the command palette lists running tmux sessions ("tmux: attach …") and starts new ones. Programs can set the clipboard with OSC 52 (tmux, vim and shells over ssh use it); they can never read it.
- **Look:** background transparency and blur, font ligatures, per-host and per-folder profiles (a red tab for ssh to production). See [docs/configuration.md](docs/configuration.md).
- **Config file:** `~/.config/neodex/config.toml` sets the theme, terminal font, hidden panels and terminal behaviour, and applies as soon as you save. "Edit config file" in the command palette creates it. See [docs/configuration.md](docs/configuration.md). Panels can also be hidden from the palette.

## Documentation

| | |
|---|---|
| [docs/configuration.md](docs/configuration.md) | The config file, theme files, fonts, hiding panels |
| [docs/cli.md](docs/cli.md) | The `neodex` / `neo` command: launching, controlling panes, completion, exit codes |
| [docs/integrations.md](docs/integrations.md) | Claude Code approvals and usage, notifications, Get It Done |
| [docs/architecture.md](docs/architecture.md) | How the Rust core and the Svelte UI fit together, module by module |
| [docs/development.md](docs/development.md) | Building, the browser preview, tests, project layout |
| [PLAN.md](../PLAN.md) | Why neoDEX exists and the roadmap |

## Privacy

Most of what neoDEX shows is read on your Mac. It contacts three places:

- **Cloudflare:** to look up your public IP.
- **1.1.1.1:** a TCP ping.
- **api.anthropic.com:** for Claude usage, using the token Claude Code keeps in your Keychain. neoDEX never refreshes or stores that token.

The control port (127.0.0.1:47821) only takes requests from your own Mac:

- The `neodex` command must send a token that changes every launch and is readable only by you.
- Requests from web pages are refused.
