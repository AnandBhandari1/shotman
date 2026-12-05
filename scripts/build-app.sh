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
echo "Building Shotman $VERSION"

perl -e 'alarm 300; exec @ARGV' swift build -c release --scratch-path .build
BIN=$(swift build -c release --scratch-path .build --show-bin-path)

APP=build/Shotman.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/ShotmanApp" "$APP/Contents/MacOS/Shotman"
sed "s/__VERSION__/$VERSION/g" Resources/Info.plist > "$APP/Contents/Info.plist"
codesign --force --deep -s - -i com.anand.shotman --options runtime --entitlements Resources/Shotman.entitlements "$APP"
cp "$BIN/shotman" build/shotman
codesign --force -s - -i com.anand.shotman.cli --options runtime --entitlements Resources/Shotman.entitlements build/shotman

echo "Done: $APP and build/shotman"

if [ "${INSTALL:-0}" = "1" ] || [[ " $* " == *" --install "* ]]; then
    pkill -x Shotman || true
    sleep 1
    rm -rf /Applications/Shotman.app
    cp -R "$APP" /Applications/Shotman.app
    echo "Installed: /Applications/Shotman.app $VERSION"
    open /Applications/Shotman.app
fi
