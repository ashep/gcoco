#!/bin/bash
# Builds build/gcoco.app from the GcocoApp target. Needs only the Xcode
# Command Line Tools. The app is ad-hoc signed and built for this Mac's CPU.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.1.0}"
APP=build/gcoco.app

swift build -c release --product GcocoApp
BIN="$(swift build -c release --show-bin-path)/GcocoApp"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/gcoco"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>gcoco</string>
  <key>CFBundleDisplayName</key><string>gcoco</string>
  <key>CFBundleIdentifier</key><string>com.github.ashep.gcoco</string>
  <key>CFBundleExecutable</key><string>gcoco</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <!-- G-code has no standard type; accept any file so it can be dropped on the Dock icon. -->
      <key>CFBundleTypeName</key><string>G-code</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.data</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $APP"
