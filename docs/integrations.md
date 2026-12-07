# Integrations

## Claude Code and Codex permission popup

When Claude Code or Codex asks for permission, neoDEX can show the request as a popup:

- **⌘↩** allows it.
- **esc** denies it.
- If you answer in the terminal instead, the popup closes on its own.
- If neoDEX is closed, or nobody answers within 9 minutes, the agent falls back to its own prompt.

### Claude Code

Add a `PermissionRequest` hook to `~/.claude/settings.json`:

```json
{
  "hooks": {
    "PermissionRequest": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "curl -s --max-time 600 -X POST http://127.0.0.1:47821/hooks/claude/permission -H \"Content-Type: application/json\" --data-binary \"@-\"",
            "timeout": 600
          }
        ]
      }
    ]
  }
}
```

### Codex

Codex uses the same hook format. Add this to `~/.codex/hooks.json`, then run `/hooks` in Codex once to review and trust it (Codex doesn't run untrusted hooks):

```json
{
  "hooks": {
    "PermissionRequest": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "curl -s --max-time 600 -X POST http://127.0.0.1:47821/hooks/codex/permission -H \"Content-Type: application/json\" --data-binary \"@-\"",
            "timeout": 600
          }
        ]
      }
    ]
  }
}
```

Codex only asks for commands that need approval (a sandbox escalation, network access, an edit outside the workspace), so the popup appears for those.

### How it works

- The hook POSTs the request to neoDEX and waits.
- neoDEX answers with the hook decision JSON, or with nothing, which hands the decision back to the agent.
- While a request waits, the Dock icon bounces if neoDEX isn't focused.

## Claude usage

The Claude Usage panel shows every limit Anthropic's usage API returns: the 5-hour session, weekly limits, per-model limits, and extra usage. Each limit shows its reset time. It's the same data as Claude Code's `/usage`.

- **Token:** read from Claude Code's Keychain item (`Claude Code-credentials`) through `/usr/bin/security`. macOS asks once to let that system tool read it.
- **Where it goes:** the token is sent only to `api.anthropic.com`.
- **No refresh:** neoDEX never refreshes the token, because that would rotate Claude Code's refresh token and could sign Claude Code out. When the token expires, the panel waits for Claude Code to refresh it.
- **How often:** every 60 s while neoDEX is focused, every 180 s when it isn't, every 10 min while the window is hidden or minimized.
- **Rate limits (HTTP 429):** waits as long as `Retry-After` asks (kept between 1 min and 2 h), or else backs off 2, 4, 8, 16, then 30 min; a success resets it. Meanwhile the panel keeps the last numbers, says how old they are, and when the next try is.

## Notifications from programs

Programs in a pane can flag their tab red and bounce the Dock icon:

| Signal | Sent by |
|---|---|
| Terminal bell (`\a`) | Most programs |
| OSC 9 (`\e]9;message\a`) | iTerm2-style tools, Claude Code |
| OSC 777 (`\e]777;notify;title;body\a`) | Ghostty, urxvt-style tools |
| OSC 99 | kitty-style tools |
| `neo notify message` | Your own scripts |

OSC 9;4 progress reports are ignored.

While neoDEX is in the background these also post a macOS notification (turn off with `notifications = false`).

The flag clears when you look at the pane. A tab also turns green when a command that ran 5 s or more finishes in a pane you aren't looking at. When neoDEX isn't focused, a command of 30 s or more bounces the Dock icon as it finishes.

## macOS integration

- **New neoDEX Tab Here:** right-click a folder in Finder › Services (or select it and use Finder › Services). It opens a tab in that folder, in the window you used last. If the item is missing, open neoDEX once, then run `/System/Library/CoreServices/pbs -update`, and check System Settings › Keyboard › Keyboard Shortcuts › Services.
- **Scripts and ssh:// links:** **neoDEX › Make neoDEX the Default Terminal** asks macOS to open `.command` and shell script files, and `ssh://` links, with neoDEX. macOS may ask you to confirm. A script runs in a new tab in its own folder; `ssh://user@host:2222` runs `ssh -p 2222 user@host`. Links are checked strictly before anything is typed into a shell: a host or user with unusual characters is refused. neoDEX never changes the default on its own.
- **Folders dropped on the Dock icon** or opened with `open -a neoDEX ~/code` open as a new tab.
- **Secure Keyboard Entry** (neoDEX menu, or the palette): turns on macOS's secure input while a neoDEX window is in front, so other apps (keyloggers, but also tools like text expanders) can't read your keystrokes. It turns off when you switch to another app and back on when you return. It lasts until you quit.

## tmux

neoDEX doesn't replace tmux's own windows with native tabs (iTerm2's `tmux -CC` mode). What it does:

- The command palette lists running sessions ("tmux: attach work", with their window count) and opens each in a new tab; "tmux: new session" starts one.
- OSC 52 clipboard: copying in tmux (with `set -g set-clipboard on`), in vim or in a shell over ssh puts the text on the Mac clipboard. Requests to read the clipboard are ignored.

## Get It Done

The Tasks tab and the Tasks panel under Network share one task list with the [Get It Done](~/Desktop/To-Do-Manager) terminal app. They use its SQLite database:

```
~/Library/Application Support/com.bushidodojosoftware.get_it_done/tasks.db
```

- Changes made in either app show up in the other within 2 s.
- Get It Done owns the schema: neoDEX never creates or migrates the database. Until Get It Done has created it, neoDEX shows how to set it up.
- Deletes are soft. They go to Get It Done's bin, and `u` restores the last one.
- When adding a task you can use these due shorthands:
  - `eod` (5 pm today) and `eob`
  - `today`, `tomorrow`, `eow`, `eom`
  - a weekday name
  - `YYYY-MM-DD` or `YYYY-MM-DD HH:MM`
- `#tag` and `@context` in a title become tags and contexts.

## Opening folders in other apps

Right-click a folder, or use **Open in…** in the file panel or the command palette.

- The folder opens with `open -a` in any of these that are installed: Finder, VS Code, Cursor, Zed, Windsurf, Sublime Text, Nova, BBEdit, Xcode, the JetBrains IDEs, Android Studio, Fork, Tower, GitHub Desktop, Sourcetree, Terminal, iTerm, Ghostty, Warp, WezTerm, Alacritty or kitty.
- Only apps on that list can be opened this way.
- The last app you used is listed first.
