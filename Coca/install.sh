#!/bin/sh
# Builds Coca and installs it to /Applications, then starts it.
set -e
cd "$(dirname "$0")"
APP=/Applications/Coca.app
pkill -x Coca || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O Coca.swift -o "$APP/Contents/MacOS/Coca"
cp icons/*.svg "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Coca</string>
<key>CFBundleIdentifier</key><string>io.github.zarigata.coca</string>
<key>CFBundleName</key><string>Coca</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign -s - --force "$APP"
open "$APP"
echo "Coca installed. Look for the skull in your menu bar."
