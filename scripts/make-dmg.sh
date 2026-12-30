#!/bin/sh
# Builds the Release app and packs it into dist/WhisperMac-<version>.dmg: a window with the app,
# a shortcut to the Applications folder and a picture saying to drag one onto the other.
# The picture is scripts/dmg-background.tiff, drawn by scripts/make-dmg-background.swift.
set -eu
cd "$(dirname "$0")/.."

xcodegen >/dev/null
xcodebuild -project WhisperMac.xcodeproj -scheme WhisperMac -configuration Release \
    -derivedDataPath .build/xcode build | grep -E "error|BUILD (SUCCEEDED|FAILED)"

app=.build/xcode/Build/Products/Release/WhisperMac.app
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
# The layout tool lives in its own Python environment, made on first use.
tool=.build/dmg-venv/bin/dmgbuild
if [ ! -x "$tool" ]; then
    python3 -m venv .build/dmg-venv
    .build/dmg-venv/bin/pip -q install dmgbuild
fi

mkdir -p dist
out="dist/WhisperMac-$version.dmg"
rm -f "$out"
"$tool" -s scripts/dmg-settings.py -D app="$app" -D background=scripts/dmg-background.tiff "WhisperMac" "$out" >/dev/null
echo "$out"
