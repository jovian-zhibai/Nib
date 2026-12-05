#!/bin/bash
set -euo pipefail

# Builds a runnable Nib.app and Nib-<version>.dmg with no Apple Developer
# account. The app is signed ad-hoc ("-"), which is enough for the machine that
# built it and for other Macs after the usual Gatekeeper "right-click → Open".
#
# Notarization is optional and deliberately not attempted here: it needs a
# Developer ID certificate and an Apple ID with a team, neither of which exists
# for this project. The commands are printed at the end if you ever get one.

APP_NAME="Nib"
VERSION=$(grep 'MARKETING_VERSION:' project.yml | grep -v CFBundle | sed 's/.*: *"\(.*\)"/\1/')

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
DIST_DIR="$PROJECT_DIR/dist"
BUILD_DIR="$PROJECT_DIR/build/Release"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
DMG_PATH="$DIST_DIR/$APP_NAME-$VERSION.dmg"
DMG_STAGING="$DIST_DIR/dmg-staging"

# xcodebuild refuses to run when xcode-select points at the Command Line Tools,
# which is the default on a machine that has Xcode installed but never selected
# it. Point at the app bundle when it exists.
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

cd "$PROJECT_DIR"
mkdir -p "$DIST_DIR"

echo "==> Version: $VERSION"

echo "==> Generating project"
xcodegen generate

echo "==> Building Release"
rm -rf "$BUILD_DIR"
xcodebuild \
    -project Nib.xcodeproj \
    -scheme Nib \
    -configuration Release \
    -derivedDataPath "$BUILD_DIR" \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    build

PRODUCT="$BUILD_DIR/Build/Products/Release/$APP_NAME.app"
if [ ! -d "$PRODUCT" ]; then
    echo "ERROR: $PRODUCT not found"
    exit 1
fi

echo "==> Staging app"
rm -rf "$APP_BUNDLE"
ditto --rsrc --extattr "$PRODUCT" "$APP_BUNDLE"

echo "==> Signing (ad-hoc)"
codesign --force --sign - \
    --entitlements Sources/nib-direct.entitlements \
    --timestamp=none \
    "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Creating DMG"
rm -f "$DMG_PATH"
rm -rf "$DMG_STAGING"
mkdir -p "$DMG_STAGING"
cp -R "$APP_BUNDLE" "$DMG_STAGING/"
# MIT requires the licence to travel with the binary
cp "$PROJECT_DIR/LICENSE" "$DMG_STAGING/License.txt"
ln -s /Applications "$DMG_STAGING/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGING" -ov -format UDZO "$DMG_PATH"
rm -rf "$DMG_STAGING"

SHA256=$(shasum -a 256 "$DMG_PATH" | cut -d' ' -f1)

echo ""
echo "==> Done"
echo "    App:    $APP_BUNDLE"
echo "    DMG:    $DMG_PATH"
echo "    SHA256: $SHA256"
echo ""
echo "The DMG is ad-hoc signed. On another Mac the first launch needs"
echo "right-click → Open (Gatekeeper will say the developer cannot be verified)."
echo ""
echo "If you ever get an Apple Developer account, notarize with:"
echo "    xcrun notarytool submit \"$DMG_PATH\" --apple-id <id> --team-id <team> --password <app-specific-password> --wait"
echo "    xcrun stapler staple \"$DMG_PATH\""
