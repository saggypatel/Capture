#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_DIR"

failures=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1" >&2; failures=$((failures + 1)); }

BUILD_LOG="${TMPDIR%/}/capture-build.log"
if "$SCRIPT_DIR/build.sh" >"$BUILD_LOG" 2>&1; then
    pass "builds Capture.app"
else
    fail "build.sh"
    cat "$BUILD_LOG" >&2
fi

APP="$PROJECT_DIR/build/Capture.app"
[[ -x "$APP/Contents/MacOS/Capture" ]] && pass "executable exists" || fail "executable exists"
[[ -f "$APP/Contents/Info.plist" ]] && pass "Info.plist exists" || fail "Info.plist exists"
[[ -f "$APP/Contents/Resources/AppIcon.icns" ]] && pass "app icon exists" || fail "app icon exists"
[[ -f "$APP/Contents/Resources/MenuBarIcon.png" ]] && pass "menu-bar icon exists" || fail "menu-bar icon exists"

if plutil -lint "$APP/Contents/Info.plist" >/dev/null 2>&1; then pass "Info.plist parses"; else fail "Info.plist parses"; fi
if /usr/bin/codesign --verify --deep --strict "$APP" >/dev/null 2>&1; then pass "bundle signature verifies"; else fail "bundle signature verifies"; fi

LSUI=$(plutil -extract LSUIElement raw -o - "$APP/Contents/Info.plist" 2>/dev/null || true)
[[ "$LSUI" == "true" ]] && pass "LSUIElement=true" || fail "LSUIElement=true"

for symbol in \
    "enum AnnotationTool" \
    "enum StudioBackground" \
    "enum CaptureRenderer" \
    "normalized image coordinates" \
    "CIGaussianBlur" \
    "CIPixellate" \
    "InlineTextField" \
    "renderExport" \
    "@objc private func copyAgain" \
    "@objc private func saveAsAction" \
    "@objc private func backgroundChanged"; do
    if grep -q "$symbol" Sources/PreviewWindow.swift; then pass "editor feature: $symbol"; else fail "editor feature: $symbol"; fi
done

for symbol in "PrivacyScanner.scan" "detectSensitiveCategories" "enum PrivacyRedactor" "addPrivacyRedactions" "Safe Copy" "contentRevision"; do
    if grep -q "$symbol" Sources/PrivacyScan.swift Sources/PrivacyPassWindow.swift Sources/PreviewWindow.swift; then
        pass "privacy pass feature: $symbol"
    else
        fail "privacy pass feature: $symbol"
    fi
done

source "$SCRIPT_DIR/toolchain.sh"
PRIVACY_TEST_DIR="$(mktemp -d "${TMPDIR%/}/capture-privacy-test.XXXXXX")"
trap 'rm -rf "$PRIVACY_TEST_DIR"' EXIT
PRIVACY_TEST_BINARY="$PRIVACY_TEST_DIR/privacy-pass-tests"
PRIVACY_TEST_LOG="$PRIVACY_TEST_DIR/test.log"
if swift_build_executable "$PRIVACY_TEST_BINARY" "$PROJECT_DIR/Sources/PrivacyScan.swift" "$PROJECT_DIR/Tests/PrivacyPassTests.swift" >"$PRIVACY_TEST_LOG" 2>&1 \
    && "$PRIVACY_TEST_BINARY" >>"$PRIVACY_TEST_LOG" 2>&1; then
    cat "$PRIVACY_TEST_LOG"
    pass "Privacy Pass unit and local OCR tests"
else
    cat "$PRIVACY_TEST_LOG" >&2
    fail "Privacy Pass unit and local OCR tests"
fi

if grep -R "open build/Capture.app\|open \".*Capture.app\"" -n scripts test 2>/dev/null >/dev/null; then
    fail "test/build scripts must not launch the app"
else
    pass "test/build scripts do not launch the app"
fi

if [[ $failures -gt 0 ]]; then
    printf '\n%d test(s) failed\n' "$failures" >&2
    exit 1
fi

printf '\nAll Capture pre-release checks passed.\n'
