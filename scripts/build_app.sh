#!/bin/bash
# Builds Nib.app without SwiftPM/xcodebuild.
#
# xcodebuild resolves the local Bonsplit package through sandbox-exec, which is
# unavailable inside a nested sandbox. This script calls the same toolchain
# (swiftc, actool, xcstringstool) directly, so it works anywhere the toolchain
# exists. Output: build/Nib.app

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

DEVELOPER="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TOOLCHAIN="$DEVELOPER/Toolchains/XcodeDefault.xctoolchain"
SWIFTC="$TOOLCHAIN/usr/bin/swiftc"
SDK="$(ls -d "$DEVELOPER"/Platforms/MacOSX.platform/Developer/SDKs/MacOSX*.sdk | tail -1)"
TARGET_ARCHS="${ARCHS:-arm64 x86_64}"
MACOS_MIN="14.0"
CONFIG="${CONFIG:-Debug}"
OPT_FLAG=""; [ "$CONFIG" = "Release" ] && OPT_FLAG="-O -whole-module-optimization"
# `#if DEBUG` only compiles when this flag is present; without it every dlog
# call evaluates to nothing even in a Debug build.
DEBUG_FLAG=""; [ "$CONFIG" = "Debug" ] && DEBUG_FLAG="-D DEBUG"
PLUGIN_PATHS="-plugin-path $TOOLCHAIN/usr/lib/swift/host/plugins -plugin-path $DEVELOPER/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"


OUT="$ROOT/build/local"
APP="$ROOT/build/Nib.app"
RES="$APP/Contents/Resources"
BUNDLE_ID="com.jovianzhibai.nib"
VERSION="1.0.0"
BUILD_NUMBER="100000"

rm -rf "$OUT" "$APP"
mkdir -p "$OUT" "$APP/Contents/MacOS" "$RES"

echo "==> Toolchain: $SWIFTC"
echo "==> SDK: $SDK"

# ---------------------------------------------------------------- Compile
# Both architectures are built and merged into one universal binary: the DMG
# is the only way most people get this app, and an arm64-only build silently
# refuses to launch on every Intel Mac.
ARCH_BINARIES=()
BONSPLIT_SOURCES=$(find Packages/Bonsplit/Sources/Bonsplit -name '*.swift' | tr '\n' ' ')
APP_SOURCES=$(find Sources -name '*.swift' | tr '\n' ' ')
for ARCH in $TARGET_ARCHS; do
    TARGET="$ARCH-apple-macos$MACOS_MIN"
    AOUT="$OUT/$ARCH"
    mkdir -p "$AOUT"

    echo "==> Compiling Bonsplit ($ARCH)"
    "$SWIFTC" -sdk "$SDK" -target "$TARGET" -swift-version 5 \
        -module-name Bonsplit \
        -emit-module -emit-module-path "$AOUT/Bonsplit.swiftmodule" \
        -emit-library -static -o "$AOUT/libBonsplit.a" \
        $PLUGIN_PATHS $OPT_FLAG \
        $BONSPLIT_SOURCES

    # ------------------------------------------------------------ Nib
    echo "==> Compiling Nib ($ARCH)"
    "$SWIFTC" -sdk "$SDK" -target "$TARGET" -swift-version 5 \
        -module-name NibCore \
        -I "$AOUT" -L "$AOUT" -lBonsplit \
        -o "$AOUT/Nib" \
        $PLUGIN_PATHS $DEBUG_FLAG $OPT_FLAG \
        $APP_SOURCES Executable/main.swift

    ARCH_BINARIES+=("$AOUT/Nib")
done

echo "==> Merging architectures"
lipo -create "${ARCH_BINARIES[@]}" -output "$OUT/Nib"
lipo -info "$OUT/Nib" | sed 's/^/   /'

# ---------------------------------------------------------------- Resources
echo "==> Compiling asset catalog"
if [ -d Sources/Resources/Assets.xcassets ]; then
    "$DEVELOPER/usr/bin/actool" Sources/Resources/Assets.xcassets \
        --compile "$RES" \
        --platform macosx \
        --minimum-deployment-target 14.0 \
        --app-icon AppIcon \
        --output-partial-info-plist "$OUT/assets-partial.plist" >/dev/null
fi

echo "==> Compiling strings"
if [ -f Sources/Resources/Localizable.xcstrings ]; then
    "$DEVELOPER/usr/bin/xcstringstool" compile Sources/Resources/Localizable.xcstrings \
        --output-directory "$RES" >/dev/null 2>&1 || echo "   (xcstringstool skipped)"
fi

echo "==> Copying resources"
for f in Sources/Resources/*; do
    case "$(basename "$f")" in
        Assets.xcassets|Localizable.xcstrings) ;;
        *) cp -R "$f" "$RES/" ;;
    esac
done

# ---------------------------------------------------------------- Info.plist
echo "==> Writing Info.plist"
cp Sources/Info.plist "$APP/Contents/Info.plist"
PB=/usr/libexec/PlistBuddy
$PB -c "Set :CFBundleDevelopmentRegion en" "$APP/Contents/Info.plist" 2>/dev/null || true
$PB -c "Set :CFBundleExecutable Nib" "$APP/Contents/Info.plist"
$PB -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"
$PB -c "Set :CFBundleName Nib" "$APP/Contents/Info.plist"
$PB -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
$PB -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
if [ -f "$OUT/assets-partial.plist" ]; then
    ICON_NAME=$($PB -c "Print :CFBundleIconName" "$OUT/assets-partial.plist" 2>/dev/null || true)
    [ -n "${ICON_NAME:-}" ] && $PB -c "Add :CFBundleIconName string $ICON_NAME" "$APP/Contents/Info.plist" 2>/dev/null || true
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

# ---------------------------------------------------------------- Binary
echo "==> Installing executable"
cp "$OUT/Nib" "$APP/Contents/MacOS/Nib"
chmod +x "$APP/Contents/MacOS/Nib"

# ---------------------------------------------------------------- Sign
echo "==> Signing (ad-hoc)"
if [ -f Sources/nib-direct.entitlements ]; then
    codesign --force --sign - --entitlements Sources/nib-direct.entitlements \
        --timestamp=none "$APP" 2>&1 | sed 's/^/   /' || true
else
    codesign --force --sign - --timestamp=none "$APP" 2>&1 | sed 's/^/   /' || true
fi
codesign --verify --deep --strict "$APP" 2>&1 | sed 's/^/   /' || true

echo "==> Done: $APP"
du -sh "$APP"
