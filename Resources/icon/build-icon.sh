#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
swiftc -O make-icon.swift -o "$TMP/shotman-make-icon"
"$TMP/shotman-make-icon" 1024 AppIcon-1024.png color
"$TMP/shotman-make-icon" 36 MenuBarTemplate@2x.png mono
"$TMP/shotman-make-icon" 18 MenuBarTemplate.png mono
rm -rf AppIcon.iconset && mkdir AppIcon.iconset
for s in 16 32 128 256 512; do
  sips -z $s $s AppIcon-1024.png --out AppIcon.iconset/icon_${s}x${s}.png >/dev/null
  d=$((s*2)); sips -z $d $d AppIcon-1024.png --out AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns AppIcon.iconset -o ../AppIcon.icns
rm -rf AppIcon.iconset
