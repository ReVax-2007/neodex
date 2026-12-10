#!/bin/sh
# Install neoDEX in one step. It checks every tool the build needs and offers to install
# what's missing (asking first), builds Ghostty's engine the first time, then builds neoDEX
# and copies it to /Applications/neoDEX.app. Run it again to update.
#
#   ./install.sh        ask before installing anything
#   ./install.sh -y     say yes to every question
set -eu
cd "$(dirname "$0")"

GHOSTTY_TAG=v1.4.0
ZIG_VERSION=0.17.0
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PATH="$HOME/.cargo/bin:$PATH"

YES=0
case "${1:-}" in
  -y|--yes) YES=1 ;;
  "") ;;
  *) echo "usage: ./install.sh [-y]"; exit 2 ;;
esac

step() { printf '\n==> %s\n' "$1"; }
fail() { printf '\n%s\n' "$1" >&2; exit 1; }
# ask QUESTION: true for yes. Reads from the terminal even when the script is piped.
ask() {
  [ "$YES" = 1 ] && return 0
  if ! (: </dev/tty) 2>/dev/null; then
    echo "$1 [y/N] (no terminal to answer on: run ./install.sh -y to accept)"
    return 1
  fi
  printf '%s [y/N] ' "$1"
  read -r answer </dev/tty || answer=
  case "$answer" in y|Y|yes|Yes|YES) return 0 ;; *) return 1 ;; esac
}

step "Checking this Mac"
[ "$(uname -s)" = Darwin ] || fail "neoDEX runs on macOS only."
[ "$(uname -m)" = arm64 ] || fail "neoDEX is built for Apple silicon (arm64) Macs only."
major="$(sw_vers -productVersion | cut -d. -f1)"
[ "$major" -ge 13 ] || fail "neoDEX needs macOS 13 or newer."
echo "macOS $(sw_vers -productVersion), Apple silicon"

step "Xcode"
if ! [ -x "$DEVELOPER_DIR/usr/bin/xcodebuild" ]; then
  echo "neoDEX needs Xcode (the full app, free from the App Store; the Command Line Tools alone aren't enough)."
  if ask "Open Xcode's App Store page now?"; then
    open "macappstore://apps.apple.com/app/id497799835"
  fi
  fail "Install Xcode, open it once, then run ./install.sh again."
fi
if ! xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
  echo "Xcode hasn't finished its first-launch setup (its extra packages and license)."
  if ask "Run it now? It asks for your password."; then
    sudo "$DEVELOPER_DIR/usr/bin/xcodebuild" -runFirstLaunch
  else
    fail "Open Xcode once (or run: sudo xcodebuild -runFirstLaunch), then run ./install.sh again."
  fi
fi
if ! xcrun metal --version >/dev/null 2>&1; then
  echo "Ghostty's engine needs Xcode's Metal shader compiler, which is a separate download (about 700 MB)."
  if ask "Download it now?"; then
    xcodebuild -downloadComponent MetalToolchain
  else
    fail "neoDEX can't be built without it. Run ./install.sh again when you're ready."
  fi
fi
echo "Xcode $(xcodebuild -version | head -1 | cut -d' ' -f2), Metal compiler ready"

step "Rust"
if ! command -v cargo >/dev/null 2>&1; then
  echo "neoDEX's background service and core are written in Rust, which isn't installed."
  if ask "Install it with rustup (from rustup.rs, into ~/.cargo and ~/.rustup; your shell's config files aren't changed)?"; then
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path --profile minimal
  else
    fail "neoDEX can't be built without Rust. Install it from https://rustup.rs and run ./install.sh again."
  fi
fi
echo "$(cargo --version)"

if [ -d vendor/ghostty/macos/GhosttyKit.xcframework ]; then
  step "Ghostty's engine: already built"
else
  step "Ghostty's engine (built once from Ghostty's source)"
  command -v git >/dev/null 2>&1 || fail "git is missing; it comes with Xcode. Open Xcode once and try again."
  mkdir -p vendor

  if ! [ -d vendor/ghostty ]; then
    if ask "Download Ghostty $GHOSTTY_TAG's source from github.com/ghostty-org/ghostty (about 50 MB)?"; then
      git clone --depth 1 --branch "$GHOSTTY_TAG" https://github.com/ghostty-org/ghostty vendor/ghostty
    else
      fail "neoDEX can't be built without Ghostty's engine."
    fi
  fi

  if [ "$(vendor/zig/zig version 2>/dev/null || true)" != "$ZIG_VERSION" ]; then
    echo "Ghostty's engine is built with Zig $ZIG_VERSION, used only for this step (kept in vendor/zig)."
    if ask "Download Zig $ZIG_VERSION from ziglang.org (about 55 MB)?"; then
      info="$(curl -fsSL https://ziglang.org/download/index.json | /usr/bin/python3 -c "
import json, sys
d = json.load(sys.stdin)['$ZIG_VERSION']['aarch64-macos']
print(d['tarball'], d['shasum'])")"
      url="${info% *}"; sum="${info#* }"
      tmp="$(mktemp -d)"
      curl -fL --progress-bar "$url" -o "$tmp/zig.tar.xz"
      echo "$sum  $tmp/zig.tar.xz" | shasum -a 256 -c - >/dev/null || fail "The Zig download didn't match its checksum; nothing was installed."
      rm -rf vendor/zig && mkdir vendor/zig
      tar -xJf "$tmp/zig.tar.xz" -C vendor/zig --strip-components 1
      rm -rf "$tmp"
    else
      fail "neoDEX can't be built without Zig $ZIG_VERSION."
    fi
  fi

  echo "Building Ghostty's engine. This takes several minutes."
  (cd vendor/ghostty && export PATH="$PWD/../zig:$PATH" && zig build \
    -Demit-xcframework=true -Demit-macos-app=false -Dxcframework-target=native -Doptimize=ReleaseFast)
fi

step "Building and installing neoDEX"
./build.sh install

if { [ ! -e "$HOME/.local/bin/neodex" ] || [ ! -e "$HOME/.local/bin/neo" ] || [ ! -e "$HOME/.local/bin/neodexd" ]; } &&
  ask "Also add the neodex and neo (open neoDEX in a folder) and neodexd (workspaces) commands to ~/.local/bin?"; then
  mkdir -p "$HOME/.local/bin"
  ln -sf /Applications/neoDEX.app/Contents/Resources/neodex "$HOME/.local/bin/neodex"
  ln -sf /Applications/neoDEX.app/Contents/Resources/neodex "$HOME/.local/bin/neo"
  ln -sf /Applications/neoDEX.app/Contents/MacOS/neodexd "$HOME/.local/bin/neodexd"
  case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "Note: ~/.local/bin isn't on your PATH." ;; esac
fi

step "Done"
echo "Open neoDEX from Applications, or run: open -a neoDEX"
