#!/bin/bash
# Builds a universal GcoCo.app and zips it for a GitHub release: build/GcoCo-<version>.zip.
# The version is VERSION in scripts/build-app.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

UNIVERSAL=1 ./scripts/build-app.sh
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' build/GcoCo.app/Contents/Info.plist)"

ZIP="build/GcoCo-$VERSION.zip"
rm -f "$ZIP"
# ditto keeps the bundle's signature and attributes intact (plain zip can break them).
ditto -c -k --keepParent build/GcoCo.app "$ZIP"

echo "Release archive: $ZIP"
shasum -a 256 "$ZIP"
echo "Publish: gh release create v$VERSION $ZIP --title \"GcoCo $VERSION\" --notes-file <notes>"
