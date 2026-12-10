# Development

This is for neoDEX Legacy, the Tauri app. Run these commands in the `legacy/` folder of the repository. The native app's development notes are in the [root README](../../README.md#development).

## Commands

```bash
npm install
npm run tauri dev      # the app with hot reload
npm run build:app      # release bundle: src-tauri/target/release/bundle/macos/neoDEX Legacy.app
npm run check          # svelte-check (types and accessibility)
npm test               # unit tests (vitest, tests/)
npm run build:dmg      # a DMG to install neoDEX Legacy in /Applications
npm run preview:ui     # the UI in a browser with a fake backend (see below)
npm run install:cli    # link neodex / neo into ~/.local/bin, install zsh completion
```

Rust tests:

```bash
cd src-tauri && cargo test --lib
```

Some tests read your real machine or need a throwaway home folder, so they're `#[ignore]`d. Run one by name:

```bash
cargo test --lib power::live -- --ignored --nocapture        # this Mac's battery readings
cargo test --lib about -- --ignored --nocapture              # the This Mac panel's facts
```

The `tasks` round-trip test is also ignored. Run it with `HOME` pointing at a temporary folder that holds a seeded Get It Done database, never your real one.

## CI

`.github/workflows/ci.yml` runs on GitHub Actions:

- **ui** (Linux, every push): `npm run check`, `npm test`, the web build, and a syntax check of the shell scripts.
- **core** (macOS, pull requests and manual runs only): `cargo test --lib`. macOS runners use a private repo's free minutes ten times as fast, so it doesn't run on every push.

## Browser preview

`preview.html` runs the real UI against a fake backend (`src/preview/`).

- **What's faked:** shells that understand `cd`, `ls`, `sleep N`, `bell`, `notify`, `echo`, `seq N` and `false` (and send the same OSC 7 / 133 marks as the zsh integration), plus stats, network, Claude usage, tasks, files, battery and folder apps.
- **When to use it:** quick UI work, and checking layouts at a fixed size without rebuilding the app.

```bash
npm run preview:ui     # opens http://localhost:1420/preview.html
```

URL parameters:

| Parameter | Effect |
|---|---|
| `?theme=dracula` | Start with a theme: any `id` in `src/lib/themes.ts` (`tron`, `nord`, `solarized-light`, …) |
| `?tab=tasks` | Open the Tasks tab |
| `?file=md` / `code` / `image` / a path | Open a file tab |
| `?empty=1` | Empty states (no tasks, no data yet) |
| `?error=1` | Error states |
| `?ratelimit=1` | Claude usage rate limited: stale numbers and the next try time |
| `?approval=1` | Show a Claude Code permission popup |
| `?configerror=1` | A config file with a mistake (the warning at the top) |
| `?quit=1` | With `?file=`: edit the file, then press ⌘Q to see the unsaved-changes prompt |

Below 1250 px wide the right rail hides, so use a wider window to see it.

## Project layout

```
bin/neodex           the launcher and control command (also installed as `neo`)
bin/_neodex          zsh completion
scripts/             install-cli.sh
tests/               unit tests and fixtures (vitest)
.github/workflows/   CI
src/                 Svelte UI (see docs/architecture.md)
src/preview/         fake backend for the browser preview
src-tauri/           Rust core, Tauri config, icons, capabilities
mockup/              the original static design mockup
docs/                this documentation
PLAN.md              why neoDEX exists, roadmap
PRODUCT.md           product notes used for design work
```

## Conventions

- **The UI owns panes and layout:** the core never tracks tabs. CLI requests that touch panes go through the UI (`cli-request` → `cli_respond`).
- **Panels are read-only views of core data,** except files, tasks and places.
- **New commands:**
  1. Add the command in Rust.
  2. Register it in `lib.rs`.
  3. Mock it in `src/preview/backend.ts` so the preview keeps working.
- **New `neodex` subcommands:** add them in `src/lib/cli.ts`, list them in `bin/neodex` (usage text and the `case`), add them to `bin/_neodex`, and document them in `docs/cli.md`.
- **Themes:** add one to `THEMES` in `src/lib/themes.ts` with a `group` (`neodex`, `dark` or `light`). For classic schemes, copy the 16 ANSI colours from the iTerm2-Color-Schemes `ghostty/` folder. `applyCss` lifts text colours to readable contrast; check new themes in the preview.
- **Colours:** use the theme's CSS variables (`--accent`, `--text`, `--muted`, `--line`, …) so every theme works, including Paper (light).
