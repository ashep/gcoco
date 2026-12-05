#!/bin/bash
# Builds build/GcoCo.app from the GcocoApp target. Needs only the Xcode
# Command Line Tools. The app is ad-hoc signed and built for this Mac's CPU;
# UNIVERSAL=1 builds for both Apple Silicon and Intel (arm64 + x86_64), as used for releases.
set -euo pipefail
cd "$(dirname "$0")/.."

# The app's version; bump it before a release (scripts/make-release.sh).
VERSION="1.0.1"
APP=build/GcoCo.app

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    BINS=()
    for TRIPLE in arm64-apple-macosx14.0 x86_64-apple-macosx14.0; do
        swift build -c release --product GcocoApp --triple "$TRIPLE"
        BINS+=("$(swift build -c release --triple "$TRIPLE" --show-bin-path)/GcocoApp")
    done
    lipo -create -output "$APP/Contents/MacOS/GcoCo" "${BINS[@]}"
else
    swift build -c release --product GcocoApp
    cp "$(swift build -c release --show-bin-path)/GcocoApp" "$APP/Contents/MacOS/GcoCo"
fi
# The icon is drawn by scripts/make-icon.swift; rerun it after changing the drawing.
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>GcoCo</string>
  <key>CFBundleDisplayName</key><string>GcoCo</string>
  <!-- Kept from when the app was called gcoco, so saved settings carry over. -->
  <key>CFBundleIdentifier</key><string>com.github.ashep.gcoco</string>
  <key>CFBundleExecutable</key><string>GcoCo</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>GcoCo sends programs to CNCjs on your local network.</string>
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
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/GcoCo"))"
