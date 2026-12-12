#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ " $* " == *" --bump "* ]]; then
    IFS=. read -r MA MI PA < VERSION
    echo "$MA.$MI.$((PA + 1))" > VERSION
    NEW=$(tr -d '[:space:]' < VERSION)
    sed -i '' -E "s/public static let version = \"[^\"]*\"/public static let version = \"$NEW\"/" Sources/ShotmanCore/Output.swift
fi

VERSION=$(tr -d '[:space:]' < VERSION)
UNIVERSAL=0
if [[ " $* " == *" --universal "* ]]; then
    UNIVERSAL=1
fi
echo "Building Shotman $VERSION$([ "$UNIVERSAL" = "1" ] && echo " (universal)" || true)"

if [ "$UNIVERSAL" = "1" ]; then
    perl -e 'alarm 600; exec @ARGV' swift build -c release --arch arm64 --arch x86_64 --scratch-path .build
    BIN=$(swift build -c release --arch arm64 --arch x86_64 --scratch-path .build --show-bin-path)
else
    perl -e 'alarm 300; exec @ARGV' swift build -c release --scratch-path .build
    BIN=$(swift build -c release --scratch-path .build --show-bin-path)
fi

APP=build/Shotman.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/ShotmanApp" "$APP/Contents/MacOS/Shotman"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
sed "s/__VERSION__/$VERSION/g" Resources/Info.plist > "$APP/Contents/Info.plist"

# Use an explicit SIGN_IDENTITY, else the first valid local code-signing certificate in Keychain
# (preserves macOS Screen Recording / Mic permissions across rebuilds), else fall back to ad-hoc (-).
SIGN_ID="${SIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
    SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' 'NR==1 && NF>=2 {print $2}')
fi

if [ -n "$SIGN_ID" ]; then
    echo "Signing with certificate: $SIGN_ID"
    codesign --force --deep -s "$SIGN_ID" -i com.anand.shotman --options runtime --entitlements Resources/Shotman.entitlements "$APP"
    cp "$BIN/shotman" build/shotman
    codesign --force -s "$SIGN_ID" -i com.anand.shotman.cli --options runtime --entitlements Resources/Shotman.entitlements build/shotman
else
    echo "Signing ad-hoc (no local code-signing certificate found)"
    codesign --force --deep -s - -i com.anand.shotman --options runtime --entitlements Resources/Shotman.entitlements -r='designated => identifier "com.anand.shotman"' "$APP"
    cp "$BIN/shotman" build/shotman
    codesign --force -s - -i com.anand.shotman.cli --options runtime --entitlements Resources/Shotman.entitlements -r='designated => identifier "com.anand.shotman.cli"' build/shotman
fi

echo "Done: $APP and build/shotman"

if [ "${INSTALL:-0}" = "1" ] || [[ " $* " == *" --install "* ]]; then
    LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    pkill -x Shotman || true
    sleep 1
    "$LSREG" -u "$PWD/$APP" 2>/dev/null || true
    rm -rf /Applications/Shotman.app
    mv "$APP" /Applications/Shotman.app
    "$LSREG" -f /Applications/Shotman.app 2>/dev/null || true
    echo "Installed: /Applications/Shotman.app $VERSION (no duplicate kept in build/)"
    open /Applications/Shotman.app
fi
