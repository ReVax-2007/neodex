#!/bin/sh
# Build, install or run neoDEX. Needs Ghostty's engine built first: ./install.sh does
# that (and everything else) in one step.
#
#   ./build.sh            build build/neoDEX.app (release)
#   ./build.sh debug      build it with a debug build of the Swift app (faster to compile)
#   ./build.sh install    build it, then copy it to /Applications/neoDEX.app
#   ./build.sh run        build it, then open it
set -eu
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PATH="$HOME/.cargo/bin:$PATH" # where rustup puts cargo
# Keep this Mac's paths (home folder, checkout) out of the binaries' panic messages.
export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$HOME=~ --remap-path-prefix=$PWD=."
cmd="${1:-release}"
case "$cmd" in
  release|install|run) config=release ;;
  debug) config=debug ;;
  *) echo "usage: ./build.sh [release|debug|install|run]"; exit 2 ;;
esac

[ -d vendor/ghostty/macos/GhosttyKit.xcframework ] || { echo "Ghostty's engine isn't built yet. Run ./install.sh, which builds it."; exit 1; }
(cd neodexd && cargo build --release)
# The app supports macOS 13, so the C code in the core (SQLite, TLS) is built for it too.
(cd corelib && MACOSX_DEPLOYMENT_TARGET=13.0 cargo build --release)
# SwiftPM doesn't notice when the Rust library it links changes, so always relink.
rm -f "app/.build/$config/NeoDEX"
(cd app && swift build -c "$config")

app=build/neoDEX.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "app/.build/$config/NeoDEX" "$app/Contents/MacOS/NeoDEX"
cp neodexd/target/release/neodexd "$app/Contents/MacOS/neodexd"
cp app/Resources/neoDEX.icns "$app/Contents/Resources/neoDEX.icns"
cp app/Resources/neodex "$app/Contents/Resources/neodex" # the `neodex [DIR]` command
cp vendor/ghostty/LICENSE "$app/Contents/Resources/Ghostty-LICENSE"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>neoDEX</string>
  <key>CFBundleIdentifier</key><string>com.neodex.native</string>
  <key>CFBundleExecutable</key><string>NeoDEX</string>
  <key>CFBundleIconFile</key><string>neoDEX</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2.0</string>
  <key>CFBundleVersion</key><string>0.2.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Folder</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>None</string>
    <key>LSItemContentTypes</key><array><string>public.folder</string></array>
  </dict></array>
</dict></plist>
PLIST
codesign --force --sign - "$app/Contents/MacOS/neodexd" "$app" >/dev/null 2>&1 || true
echo "Built $app"

case "$cmd" in
  install)
    dest=/Applications/neoDEX.app
    if pgrep -f "^$dest/Contents/MacOS/" >/dev/null; then
      echo "neoDEX is running from $dest. Quit it (⌘Q) and run this command again."
      exit 1
    fi
    if [ "$(defaults read "$dest/Contents/Info" CFBundleIdentifier 2>/dev/null)" = dev.neodex.app ]; then
      echo "Replacing the legacy (Tauri) neoDEX in $dest. Install it as neoDEX Legacy with: cd legacy && npm run install:app"
    fi
    rm -rf "$dest"
    ditto "$app" "$dest"
    echo "Installed $dest"
    echo "If neodexd was already running, the old one keeps running until you stop it: $dest/Contents/MacOS/neodexd stop"
    ;;
  run) open "$app" ;;
esac
