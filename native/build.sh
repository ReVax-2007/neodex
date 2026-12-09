#!/bin/sh
# Build native neoDEX into native/build/NeoDEX.app: the daemon, then the app.
# Needs GhosttyKit built first (see README.md).
set -eu
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
config="${1:-release}"

[ -d vendor/ghostty/macos/GhosttyKit.xcframework ] || { echo "Build GhosttyKit first (README.md)"; exit 1; }
(cd neodexd && cargo build --release)
# The app supports macOS 13, so the C code in the core (SQLite, TLS) is built for it too.
(cd corelib && MACOSX_DEPLOYMENT_TARGET=13.0 cargo build --release)
(cd app && swift build -c "$config")

app=build/NeoDEX.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "app/.build/$config/NeoDEX" "$app/Contents/MacOS/NeoDEX"
cp neodexd/target/release/neodexd "$app/Contents/MacOS/neodexd"
mkdir -p "$app/Contents/Resources"
cp ../src-tauri/icons/icon.icns "$app/Contents/Resources/neoDEX.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>neoDEX</string>
  <key>CFBundleIdentifier</key><string>com.neodex.native</string>
  <key>CFBundleExecutable</key><string>NeoDEX</string>
  <key>CFBundleIconFile</key><string>neoDEX</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - "$app/Contents/MacOS/neodexd" "$app" >/dev/null 2>&1 || true
echo "Built $app"
