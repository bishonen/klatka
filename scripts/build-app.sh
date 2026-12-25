#!/bin/bash
# Builds Klatka.app next to the package, or in another folder: build-app.sh [folder]. Needs only the Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."; VERSION=3.2; DEST="${1:-$(pwd)}"; mkdir -p "$DEST"; DEST="$(cd "$DEST" && pwd -P)"
swift build -c release --product KlatkaApp
swift build -c release --product klatka
[ -x Tools/ffmpeg ] && [ -d Tools/exiftool ] || scripts/fetch-tools.sh
if pgrep -qf "$DEST/Klatka.app/Contents/MacOS/Klatka"; then echo "Klatka is open. Quit it first, then run this again."; exit 1; fi
APP="$DEST/Klatka.app"; A="$APP/Contents"
rm -rf "$APP"; mkdir -p "$A/MacOS" "$A/Resources" "$A/Helpers"
cp .build/release/KlatkaApp "$A/MacOS/Klatka"; cp .build/release/klatka Tools/ffmpeg Tools/ffprobe "$A/Helpers/"
# without the names of the folders it was built in
strip -S -x "$A/MacOS/Klatka" "$A/Helpers/klatka" 2>/dev/null
cp -R Tools/exiftool "$A/Resources/"; cp Resources/* "$A/Resources/"
mkdir "$A/Resources/Licences"; cp Tools/ffmpeg-LICENSE.txt Tools/ffmpeg-SOURCE.txt "$A/Resources/Licences/"; cp LICENSE "$A/Resources/Licences/Klatka-LICENSE.txt"; cp THIRD-PARTY.md "$A/Resources/Licences/"
if [ ! -f scripts/Klatka.icns ]; then T=$(mktemp -d)/Klatka.iconset; swift scripts/icon.swift "$T"; iconutil -c icns "$T" -o scripts/Klatka.icns; fi
cp scripts/Klatka.icns "$A/Resources/"
cat > "$A/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Klatka</string><key>CFBundleIdentifier</key><string>io.github.bishonen.klatka</string><key>CFBundleExecutable</key><string>Klatka</string>
<key>CFBundleIconFile</key><string>Klatka</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>$VERSION</string><key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>26.0</string><key>LSArchitecturePriority</key><array><string>arm64</string></array><key>NSHighResolutionCapable</key><true/><key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSLocalNetworkUsageDescription</key><string>Klatka reads your photos and videos from the NAS. It never changes them.</string>
</dict></plist>
P
for x in "$A/Helpers/"*; do codesign --force --sign - "$x"; done
codesign --force --sign - "$APP"; codesign --verify --deep --strict "$APP"
echo "Built $APP"
