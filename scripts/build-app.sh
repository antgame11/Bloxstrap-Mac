#!/bin/sh
# Builds dist/Bloxstrap.app. Set UNIVERSAL=1 for a binary that runs on Apple silicon and Intel.
# Set SIGN_IDENTITY to sign with a real certificate instead of ad hoc.
set -eu

cd "$(dirname "$0")/.."

# SwiftUI's macros ship with Xcode, not with the Command Line Tools.
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

PRODUCT="Macblox"
NAME="Bloxstrap"
BUNDLE_ID="io.github.macblox"
VERSION="0.9.0"
APP="dist/$NAME.app"

if [ "${UNIVERSAL:-0}" = "1" ]; then
    set -- -c release --arch arm64 --arch x86_64
else
    set -- -c release
fi

swift build "$@" --product "$PRODUCT"
BIN="$(swift build "$@" --show-bin-path)/$PRODUCT"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$NAME"
cp -R Resources/. "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$NAME</string>
    <key>CFBundleDisplayName</key><string>$NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key><string>$NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
    <key>NSHumanReadableCopyright</key><string>GPL-3.0. A rewrite of AppleBlox.</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key><string>$BUNDLE_ID.launch</string>
            <key>CFBundleURLSchemes</key><array><string>macblox</string></array>
        </dict>
        <dict>
            <key>CFBundleURLName</key><string>Roblox links</string>
            <!-- Never becomes the Roblox link handler unless the user turns on delegation. -->
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>CFBundleURLSchemes</key><array><string>roblox</string><string>roblox-player</string></array>
        </dict>
    </array>
</dict>
</plist>
PLIST

codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
echo "Built $APP"
