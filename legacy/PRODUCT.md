# Product

<!-- impeccable:product-schema 1 -->

> Written during an unattended agent pass (no interview was possible). Every fact below comes from the
> user's own requests earlier in the session or from PLAN.md; nothing was invented. Inferred items are
> marked *(inferred)*. Unknowns are listed under Open Questions.

## Platform

web

(A Tauri 2 desktop app: Svelte 5 UI in the macOS system WebView. macOS first on Apple Silicon; Windows and Linux maybe later.)

## Users

The user themself: a developer who works in the terminal all day and runs Claude Code and other AI CLIs. It is a personal tool for now.

## Product Purpose

neoDEX is a successor to eDEX-UI (the sci-fi / TRON-style fullscreen terminal and system monitor, archived in 2021). It should look and open like the original: typing `neodex` in a terminal opens it fullscreen in the current directory, with the shell in the centre, the files of the current directory at the bottom, the system panel on the left and the network panel on the right.

Success: it can be the window the user actually works in, with the shell first and the monitoring calm around it, while being far lighter than eDEX (Tauri instead of Electron, stats read in-process).

## Positioning

The eDEX-UI experience rebuilt to be a usable daily tool: native arm64, low idle cost, panels that do things (open and edit files, `cd` by clicking a folder, drag paths into the shell), plus features for working with AI agents (an approval popup for agent permission requests and Claude plan usage).

## Operating Context

- Launched from a terminal with `neodex [dir]`; runs fullscreen on MacBook displays (about 1512×982 and 1728×1117 CSS px); can also be a smaller window. Below 1250 px wide the right rail hides.
- Claude Code's `PermissionRequest` hook posts to neoDEX; the popup answers Allow (⌘↩) or Deny (esc). Claude Code falls back to its own prompt if neoDEX is closed or no one answers.
- Claude usage is read from Anthropic's usage API with the token Claude Code stores in the Keychain.

## Capabilities and Constraints

- Terminal (xterm.js, WebGL) with file tabs beside it.
- System panel: clock, date, uptime, power, hardware, CPU graphs, temperature, cores, tasks, memory grid, swap, top processes.
- Network panel: state, IPv4, ping, public IP, DNS, traffic graph.
- Claude usage: every limit the API returns (session, weekly, per-model, extra usage) with reset times.
- Filesystem panel: follows the shell's directory; grid or list; dotfiles toggle; click folder to `cd`, file to open; drag entry onto terminal to type its path.
- In-app viewing/editing for code, markdown and text; images previewed; other files open externally.
- Drag files from Finder into the terminal to insert their paths.
- Themes: Tron, Amber, Ghost, Phosphor, Crimson, Synth, Paper (light). Muted and dim-accent text is forced to at least 4.6:1 contrast.
- Approval popup for AI agent permission requests (modelled on the PhoneBox app).

## Brand Commitments

- Name: **neoDEX** in the UI; `neodex` for the command and packages.
- The eDEX-UI sci-fi world is pinned by the user: monospace terminal, uppercase tracked panel labels, accent-coloured thin rules, dot-grid background, big thin clock. Changes are refinement, not redesign.
- The user complained of "too much movement from stats": motion must stay calm.

## Evidence on Hand

- `mockup/index.html`: the original static design mockup.
- `src-tauri/icons/logo-source.jpg`: app logo.
- No users, testimonials or benchmarks beyond the user; do not fabricate any.

## Product Principles

1. The shell comes first; every panel is peripheral and must not compete with it.
2. Feels like eDEX-UI, works like a modern tool.
3. Calm over busy: data updates without jitter or attention-grabbing motion.
4. Agent-aware: a permission request is never missed and never approved by accident.

## Open Questions

1. Primary use: daily-driver terminal, a status wall on a second monitor, or both?
2. Touchscreen / on-screen keyboard: needed?
3. Distribution: personal only, or published?
4. Windows/Linux timing.
