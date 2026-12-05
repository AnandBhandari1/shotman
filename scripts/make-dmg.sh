#!/bin/bash
# Builds build/Shotman-<version>.dmg from build/Shotman.app (run scripts/build-app.sh first).
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(tr -d '[:space:]' < VERSION)
[ -d build/Shotman.app ] || scripts/build-app.sh
STAGE=$(mktemp -d)
cp -R build/Shotman.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
OUT="build/Shotman-$VERSION.dmg"
rm -f "$OUT"
hdiutil create -volname "Shotman" -srcfolder "$STAGE" -ov -format UDZO "$OUT" >/dev/null
rm -rf "$STAGE"
echo "Done: $OUT"
