#!/bin/bash
# Build SyncFoldr (release) and assemble an ad-hoc signed build/SyncFoldr.app bundle.
# Requires only the Xcode Command Line Tools (swift, codesign). No Homebrew.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP_NAME="SyncFoldr"
BUNDLE_ID="com.syncfoldr.app"
VERSION="1.0.0"
BUILD_NUMBER="1"
MIN_MACOS="14.0"
APP_DIR="$ROOT/build/$APP_NAME.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

echo "==> Building $APP_NAME (release)"
SWIFT_SDK_ARGS=()
# Some Command Line Tools installs ship an SDK whose SwiftUI declares @State as
# a macro without bundling the SwiftUIMacros plugin. Fall back to the newest
# SDK whose SwiftUI still compiles it directly, when one is installed.
if ! swift build -c release --product "$APP_NAME" 2>/tmp/syncfoldr-build.log; then
  if grep -q "SwiftUIMacros" /tmp/syncfoldr-build.log; then
    FALLBACK_SDK=""
    for candidate in /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk; do
      if [[ -d "$candidate" ]] && ! grep -q 'macro State<' "$candidate/System/Library/Frameworks/SwiftUICore.framework/Modules/SwiftUICore.swiftmodule/arm64e-apple-macos.swiftinterface" 2>/dev/null; then
        FALLBACK_SDK="$candidate"
        break
      fi
    done
    if [[ -n "$FALLBACK_SDK" ]]; then
      echo "    default SDK lacks SwiftUIMacros; retrying with $(basename "$FALLBACK_SDK")"
      SWIFT_SDK_ARGS=(--sdk "$FALLBACK_SDK")
      swift build -c release --product "$APP_NAME" ${SWIFT_SDK_ARGS[@]+"${SWIFT_SDK_ARGS[@]}"}
    else
      cat /tmp/syncfoldr-build.log >&2
      echo "error: build failed" >&2
      exit 1
    fi
  else
    cat /tmp/syncfoldr-build.log >&2
    echo "error: build failed" >&2
    exit 1
  fi
fi

BIN_PATH="$(swift build -c release --show-bin-path ${SWIFT_SDK_ARGS[@]+"${SWIFT_SDK_ARGS[@]}"})/$APP_NAME"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "error: built binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Assembling $APP_DIR"
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod 755 "$MACOS_DIR/$APP_NAME"
# Drop local symbols: ~60% smaller binary, crash logs still symbolicate public frames.
strip -x "$MACOS_DIR/$APP_NAME"

# Optional icon, if assets/AppIcon.icns exists.
if [[ -f "$ROOT/assets/AppIcon.icns" ]]; then
  cp "$ROOT/assets/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>$MIN_MACOS</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 SyncFoldr. All rights reserved.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>SyncFoldr mounts SMB shares and runs secure file transfers with system tools for your sync jobs.</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_smb._tcp</string>
        <string>_sftp-ssh._tcp</string>
    </array>
    <key>NSLocalNetworkUsageDescription</key>
    <string>SyncFoldr connects to SMB shares and SFTP hosts on your local network for two-way folder sync.</string>
</dict>
</plist>
PLIST

# PkgInfo keeps Finder and LaunchServices happy on non-standard volumes.
printf 'APPL????' > "$CONTENTS/PkgInfo"

# Strip extended attributes and AppleDouble sidecars (._*) that non-APFS volumes
# create beside each file, then sign. Sidecars inside a bundle break codesign.
xattr -cr "$APP_DIR" 2>/dev/null || true
find "$APP_DIR" -name '._*' -delete 2>/dev/null || true

echo "==> Signing (ad-hoc)"
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR" || true

# Remove sidecars recreated by the volume after signing (they are outside the seal).
find "$APP_DIR" -name '._*' -delete 2>/dev/null || true

echo "==> Built $APP_DIR"
echo "    open \"$APP_DIR\""
