#!/bin/bash
# Builds Mac-DC.app (menu-bar app) into DesktopCompanion/build/.
# Bundles whatever characters and music are in Assets/ (they are copied to ~/Library/Application Support/Mac-DC
# on first launch, where imports and downloads also go). Your API key is never put into the app: the app reads
# ~/Library/Application Support/Mac-DC/config.json (use --install-config to copy ./config.json there).
# Usage: scripts/build-app.sh [--install-config]
set -euo pipefail
cd "$(dirname "$0")/.."    # DesktopCompanion/

APP="build/Mac-DC.app"
VERSION="1.0"

echo "Building release binary…"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/DesktopCompanion"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Mac-DC"

echo "Drawing icon…"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
swift scripts/make-icon.swift "$tmp/AppIcon.iconset"
iconutil -c icns "$tmp/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

echo "Bundling assets…"
mkdir -p "$APP/Contents/Resources/Assets"
for kind in Spine Live2D Music; do
  mkdir -p "$APP/Contents/Resources/Assets/$kind"
  find "Assets/$kind" -mindepth 1 -maxdepth 1 ! -name README.md ! -name ".*" -exec cp -R {} "$APP/Contents/Resources/Assets/$kind/" \;
done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Mac-DC</string>
  <key>CFBundleDisplayName</key><string>Mac-DC</string>
  <key>CFBundleIdentifier</key><string>io.github.intfloatjohn.mac-dc</string>
  <key>CFBundleExecutable</key><string>Mac-DC</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Copyright © 2026 John PJ. MIT License.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null
echo "Built $APP ($(du -sh "$APP" | cut -f1))"

if [[ "${1:-}" == "--install-config" && -f config.json ]]; then
  support="$HOME/Library/Application Support/Mac-DC"
  mkdir -p "$support"
  cp -n config.json "$support/config.json" && chmod 600 "$support/config.json" && echo "Copied config.json to $support"
fi
echo "Open it with: open \"$APP\""
