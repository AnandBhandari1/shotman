#!/bin/bash
# Builds build/Shotman-<version>.dmg from build/Shotman.app or /Applications/Shotman.app.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(tr -d '[:space:]' < VERSION)
if [ -d build/Shotman.app ]; then
    SRC=build/Shotman.app
elif [ -d /Applications/Shotman.app ]; then
    SRC=/Applications/Shotman.app
else
    scripts/build-app.sh
    SRC=build/Shotman.app
fi
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "$SRC" "$STAGE/Shotman.app"
ln -s /Applications "$STAGE/Applications"
OUT="build/Shotman-$VERSION.dmg"
rm -f "$OUT"
hdiutil create -volname "Shotman" -srcfolder "$STAGE" -ov -format UDZO "$OUT" >/dev/null
echo "Done: $OUT"
