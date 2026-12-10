# The `neodex` command

`neodex` and `neo` are the same command (`bin/neodex`). It launches neoDEX and controls a running copy. `neo help` prints the summary below; `neo help COMMAND` or `neo COMMAND --help` explains one command. Help works whether or not neoDEX is running.

## Install

```bash
npm run install:cli
```

This links both names into `~/.local/bin` and installs zsh completion (`bin/_neodex`). The completion goes in the first of these that exists:

1. oh-my-zsh's `$ZSH_CUSTOM/completions`
2. Homebrew's `share/zsh/site-functions`
3. `~/.zfunc`, in which case add `fpath=(~/.zfunc $fpath)` to `~/.zshrc` before `compinit`

Open a new shell (or `exec zsh`) afterwards.

Completion covers:

- the commands and every flag
- `-d right|down`
- folders after `-c`, and when launching
- commands after `split` and `new-tab`
- live pane ids after `-t`, each shown with its status and folder

## Launching

```
neo [DIR]
```

- Opens neoDEX fullscreen in `DIR`, or in the current folder when no `DIR` is given.
- If neoDEX is already open, it adds a tab in that folder instead.
- The app detaches, so closing the terminal you launched it from doesn't close it.

| Option | |
|---|---|
| `-h`, `--help` | Show help |
| `-V`, `--version` | Print the version (`neoDEX 0.1.0`) |

## Controlling a running neoDEX

| Command | What it does |
|---|---|
| `ls [--json]` | List every pane: tab, id (`*` marks the focused pane), status, program and folder. |
| `split [-d right\|down] [-t PANE] [-- CMD…]` | Split a pane and print the new pane's id. It runs `CMD` in the new shell if given. |
| `new-tab [-c DIR] [-- CMD…]` | Open a tab, by default in the calling pane's folder, and print its pane id. |
| `send [-t PANE] [--no-enter] TEXT…` | Type text into a pane's shell and press Enter. |
| `capture [-t PANE] [-n LINES]` | Print what a pane shows, or the last `LINES` lines of its scrollback. |
| `focus -t PANE` | Switch to a pane and its tab. |
| `close [-t PANE]` | Close a pane and end its shell. |
| `notify [-t PANE] [MESSAGE…]` | Mark the tab red until you look at it. The Dock icon bounces if neoDEX isn't focused. |
| `rename [-t PANE] [NAME…]` | Name the pane's tab. Without a name, the tab shows its folder or program again. |
| `help [COMMAND]` | Show help. |

`PANE` is a pane id from `neo ls`. Inside neoDEX, `-t` defaults to the pane the command runs in. Outside neoDEX, it defaults to the focused pane.

`ls` status values:

| Status | Meaning |
|---|---|
| `idle` | At the prompt |
| `running` | A program is in the foreground |
| `done` | A command of 5 s or more finished while you weren't looking |
| `attention` | A bell, a desktop notification or `neo notify` |

`ls --json` prints an array of `{tab, tabName, pane, focused, status, program, cwd}`.

### Examples

```bash
# Run the dev server below this pane, then check on it later
id=$(neo split -d down -- npm run dev)
neo capture -t "$id" -n 20

# A test watcher in its own tab
neo new-tab -c ~/code/api -- cargo watch -x test

# Tell me when a long job is done
make release; neo notify "release build finished"

# Type into another pane without running it
neo send -t 3 --no-enter git commit -m ""
```

## Environment

| Variable | |
|---|---|
| `NEODEX_APP` | Path to `neoDEX Legacy.app` (default: this repo's release build, else `/Applications/neoDEX Legacy.app`) |
| `NEODEX_PANE` | Set in each neoDEX shell: that pane's id |
| `NEODEX_PORT` | Set in each neoDEX shell: the control port (default 47821) |

## Exit status

| Code | Meaning |
|---|---|
| 0 | OK |
| 1 | Bad usage, or the command failed (for example, no such pane) |
| 4 | neoDEX isn't running, or didn't answer within 15 s |

## How it works

- Each launch writes a random token to `~/Library/Application Support/dev.neodex.app/cli-token`, readable only by you.
- The command POSTs its arguments, NUL-separated, to `127.0.0.1:47821/cli` with that token in a header. It never puts the token on the command line, where `ps` would show it.
- The Rust core passes the request to the UI, which owns the panes, and returns the answer.
- Requests without the token are refused, and so are requests that carry a browser `Origin` header.
