# Configuration

neoDEX reads `~/.config/neodex/config.toml`. Saved changes apply within about two seconds; there's no need to restart. Run **Edit config file** from the command palette (⇧⌘P) to create the file from a commented template and open it in a tab.

```toml
theme = "ghostty:Kanagawa Wave"
font-family = "JetBrains Mono"
font-size = 14
hide-panels = ["battery", "this-mac"]
cursor-style = "bar"
scrollback-lines = 50000
toggle-hotkey = "Ctrl+`"
```

| Setting | Values |
|---|---|
| `theme` | A built-in theme id, a Ghostty theme, or a theme file (see below) |
| `font-family` | Any installed monospace font. Falls back to SF Mono, then Menlo. Nerd Font icons work with any font (a symbols-only Nerd Font is built in) |
| `font-size` | 8 to 32. ⌘= / ⌘- change it for the session; ⌘0 goes back to this value |
| `hide-panels` | Any of `battery`, `processes`, `network`, `commands`, `tasks`, `claude`, `this-mac`. ⌘B hides all of them at once |
| `cursor-style` | `block` (default), `bar` or `underline` |
| `cursor-blink` | `true` (default) or `false` |
| `scrollback-lines` | Lines each pane keeps, 1000 to 100000 (default 10000) |
| `copy-on-select` | `true` copies text as soon as you select it (default `false`) |
| `option-as-alt` | `true` (default): ⌥ is Meta/Alt, so ⌥B / ⌥F jump words. `false`: ⌥ types characters such as € or # |
| `paste-protection` | `true` (default): pasting several lines into a shell without bracketed paste asks first |
| `notifications` | `true` (default): a macOS notification when a command of 30 s or more finishes, or a program asks for attention, while neoDEX is in the background. macOS asks once to allow them |
| `toggle-hotkey` | A system-wide shortcut that brings neoDEX to the front, or hides it when it's already there. Examples: ``"Ctrl+`"``, `"Alt+Space"`, `"CmdOrCtrl+Shift+Space"`. Off unless set. If another app already uses it, neoDEX says so at the top of the window |

If the file has a mistake (an unknown setting, a value out of range, broken TOML), neoDEX keeps the defaults and shows the problem at the top of the window until you fix it.

The config's theme applies at launch and whenever you save the file. In between, the theme picker and the command palette can still switch themes.

## Themes

**Built-in ids:**

- neoDEX: `tron`, `amber`, `ghost`, `phosphor`, `crimson`, `synth`, `paper`.
- Dark: `dracula`, `nord`, `catppuccin-mocha`, `tokyo-night`, `gruvbox-dark`, `one-dark`, `solarized-dark`, `rose-pine`, `monokai-pro`, `iterm2`.
- Light: `catppuccin-latte`, `solarized-light`, `github-light`, `gruvbox-light`.

**Ghostty themes:** `"ghostty:<name>"` loads one of the themes that ship with Ghostty (when Ghostty is installed), or one in `~/.config/ghostty/themes`. Names are the file names, such as `"ghostty:Everforest Dark Hard"`.

**Your own files:** put them in `~/.config/neodex/themes` and use `"file:<file name>"`. Two formats work:

- Ghostty's (`palette = 0=#rrggbb` … `background = …`, `foreground = …`)
- iTerm2's `.itermcolors` (export one from iTerm2's Profiles › Colors › Color Presets)

In the command palette, type at least two letters of a theme's name to find Ghostty themes and your files ("Theme: Ghostty › …").

Imported themes keep the file's terminal colours exactly. The window's colours (panels, borders, accent) are picked from the palette, and text is lifted to readable contrast where the palette is too faint.

## Hiding panels

Hide a panel for good with `hide-panels`, or for this Mac with **Hide … panel** in the command palette. A panel hidden in the config file stays hidden until it's removed from there.

## Other settings

- **Shell integration:** set `NEODEX_SHELL_INTEGRATION=0` in your environment to start zsh, bash or fish without neoDEX's hooks.
- **Other preferences:** theme, terminal text size, pinned folders and hidden panels chosen in the app are remembered in the app's own storage, not in this file.
