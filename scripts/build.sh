#!/bin/bash
# Builds Capture.app into build/Capture.app (override with CAPTURE_BUILD_DIR).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/toolchain.sh"

BUILD_DIR="${CAPTURE_BUILD_DIR:-$PROJECT_DIR/build}"
APP_BUNDLE="$BUILD_DIR/Capture.app"
RESOURCES_DIR="$PROJECT_DIR/Resources"
SOURCES_DIR="$PROJECT_DIR/Sources"

echo "==> Toolchain"
echo "    swiftc: $SWIFTC"
if [[ "$USE_ZIG" == "1" ]]; then
    echo "    linker: $ZIG (zig cc fallback)"
else
    echo "    linker: standard Swift driver"
fi
echo "    target: $APPLE_TARGET"

# Share the resolved toolchain with generate-icons.sh.
export SWIFTC
export SDK="${SDK:-}"
if [[ -n "${ZIG:-}" ]]; then
    export ZIG
fi

# 1. Icons: render when missing or when the generator changed.
NEED_ICONS=0
for asset in \
    "$RESOURCES_DIR/AppIcon.icns" \
    "$RESOURCES_DIR/MenuBarIcon.png" \
    "$RESOURCES_DIR/MenuBarIcon@2x.png" \
    "$RESOURCES_DIR/MenuBarIcon@3x.png"; do
    if [[ ! -f "$asset" || "$SCRIPT_DIR/GenerateIcons.swift" -nt "$asset" ]]; then
        NEED_ICONS=1
    fi
done
if [[ "$NEED_ICONS" == "1" || "${CAPTURE_REGENERATE_ICONS:-0}" == "1" ]]; then
    "$SCRIPT_DIR/generate-icons.sh"
fi

# 2. Compile the app.
echo "==> Compiling Capture"
mkdir -p "$BUILD_DIR"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
swift_build_executable "$APP_BUNDLE/Contents/MacOS/Capture" "$SOURCES_DIR"/*.swift

# 3. Assemble the bundle (only the needed resources, to keep it small).
cp "$RESOURCES_DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$RESOURCES_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$RESOURCES_DIR/MenuBarIcon.png" "$RESOURCES_DIR/MenuBarIcon@2x.png" "$RESOURCES_DIR/MenuBarIcon@3x.png" \
    "$APP_BUNDLE/Contents/Resources/"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

# 4. Ad-hoc sign so macOS treats the bundle as a stable app identity for TCC and notifications.
if command -v codesign >/dev/null 2>&1; then
    echo "==> Ad-hoc signing"
    # Finder/provenance extended attributes copied from the build folder make codesign refuse.
    xattr -cr "$APP_BUNDLE" >/dev/null 2>&1 || true
    codesign --force --sign - --identifier com.sagarpatel.capture --timestamp=none "$APP_BUNDLE"
else
    echo "warning: codesign not found; skipping ad-hoc signature" >&2
fi

BINARY_SIZE="$(du -h "$APP_BUNDLE/Contents/MacOS/Capture" | cut -f1 | tr -d '[:space:]')"
APP_SIZE="$(du -sh "$APP_BUNDLE" | cut -f1 | tr -d '[:space:]')"
echo "==> Built $APP_BUNDLE"
echo "    binary: $BINARY_SIZE   app bundle: $APP_SIZE"
echo "    Launch: open \"$APP_BUNDLE\""
