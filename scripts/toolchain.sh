#!/bin/bash
# Shared toolchain detection for Capture's build scripts (sourced, not executed).
#
# Normal path: Xcode / Command Line Tools with a working `xcrun swiftc`.
# Fallback path: compile objects with a standalone Swift toolchain and link them with Zig,
# for machines whose system developer tools are missing or broken. Override with:
#   SWIFTC=/path/to/swiftc SDK=/path/to/MacOSX.sdk [ZIG=/path/to/zig] ./scripts/build.sh
#   CAPTURE_TOOLCHAIN=/path/to/toolchain ./scripts/build.sh
#
# The fallback expects a toolchain directory laid out as:
#   <toolchain>/swift-expanded/swift-*/Payload/usr/bin/swiftc
#   <toolchain>/MacOSX*.sdk
#   <toolchain>/zig-*/zig

APPLE_MIN_VERSION="13.0"
ARCH="${CAPTURE_ARCH:-$(uname -m)}"
APPLE_TARGET="${ARCH}-apple-macos${APPLE_MIN_VERSION}"
case "$ARCH" in
    arm64) ZIG_TARGET="aarch64-macos.${APPLE_MIN_VERSION}" ;;
    x86_64) ZIG_TARGET="x86_64-macos.${APPLE_MIN_VERSION}" ;;
    *)
        echo "error: unsupported architecture '$ARCH' (set CAPTURE_ARCH=arm64 or x86_64)" >&2
        exit 1
        ;;
esac

DETECTED_SWIFTC=""
DETECTED_SDK=""
DETECTED_ZIG=""

find_bundled_toolchain() {
    local tc matches swiftc sdk zig
    local candidates=()
    if [[ -n "${CAPTURE_TOOLCHAIN:-}" ]]; then
        candidates+=( "$CAPTURE_TOOLCHAIN" )
    fi
    candidates+=( "${TMPDIR%/}/opencode/toolchain" )

    for tc in "${candidates[@]}"; do
        [[ -d "$tc" ]] || continue

        matches=( "$tc"/swift-expanded/swift-*/Payload/usr/bin/swiftc )
        swiftc="${matches[0]:-}"
        [[ -n "$swiftc" && -x "$swiftc" ]] || continue

        matches=( "$tc"/MacOSX*.sdk )
        sdk="${matches[0]:-}"
        [[ -n "$sdk" && -d "$sdk" ]] || continue

        matches=( "$tc"/zig-*/zig )
        zig="${matches[0]:-}"
        [[ -n "$zig" && -x "$zig" ]] || continue

        DETECTED_SWIFTC="$swiftc"
        DETECTED_SDK="$sdk"
        DETECTED_ZIG="$zig"
        return 0
    done
    return 1
}

USE_ZIG=0
if [[ -n "${SWIFTC:-}" ]]; then
    if [[ -n "${ZIG:-}" ]]; then
        USE_ZIG=1
    fi
elif command -v xcrun >/dev/null 2>&1 \
    && xcrun --find swiftc >/dev/null 2>&1 \
    && xcrun --show-sdk-path >/dev/null 2>&1; then
    SWIFTC="$(xcrun --find swiftc)"
    SDK="${SDK:-$(xcrun --show-sdk-path)}"
else
    if find_bundled_toolchain; then
        : "${SWIFTC:=$DETECTED_SWIFTC}"
        : "${SDK:=$DETECTED_SDK}"
        : "${ZIG:=$DETECTED_ZIG}"
        USE_ZIG=1
    else
        echo "error: No working Swift toolchain found." >&2
        echo "       Install Xcode Command Line Tools, or set SWIFTC and SDK (and optionally ZIG)." >&2
        echo "       See README.md > Building." >&2
        exit 1
    fi
fi

if [[ -z "${SDK:-}" ]] && command -v xcrun >/dev/null 2>&1; then
    SDK="$(xcrun --show-sdk-path 2>/dev/null || true)"
fi

if [[ "$USE_ZIG" == "1" ]]; then
    if [[ -z "${SDK:-}" || ! -d "$SDK" ]]; then
        echo "error: A valid SDK path is required when using the Zig fallback (set SDK=...)." >&2
        exit 1
    fi
    if [[ -z "${ZIG:-}" || ! -x "$ZIG" ]]; then
        echo "error: ZIG is not executable: '${ZIG:-}'" >&2
        exit 1
    fi
    if [[ ! -x "$SWIFTC" ]]; then
        echo "error: SWIFTC is not executable: '$SWIFTC'" >&2
        exit 1
    fi
    SWIFT_ROOT="$(cd "$(dirname "$SWIFTC")/.." && pwd)"
    if command -v python3 >/dev/null 2>&1; then
        PYTHON="$(command -v python3)"
    else
        PYTHON="/usr/bin/python3"
    fi
    if [[ ! -x "$PYTHON" ]]; then
        echo "error: python3 is required for the Zig fallback linker-option extraction." >&2
        exit 1
    fi
fi

# Extracts LC_LINKER_OPTION entries from a 64-bit little-endian Mach-O object in order.
# Swift's autolink options (for example "-framework AppKit") live in this load command;
# passing every token through in order lets Zig's linker resolve the Swift runtime and SDK.
extract_linker_options() {
    local object="$1"
    local output="$2"
    "$PYTHON" - "$object" > "$output" <<'PYTHON'
import struct
import sys

with open(sys.argv[1], "rb") as handle:
    data = handle.read()

magic = struct.unpack_from("<I", data, 0)[0]
if magic != 0xFEEDFACF:
    raise SystemExit("unexpected Mach-O magic 0x%08x (expected 64-bit little-endian)" % magic)

ncmds = struct.unpack_from("<I", data, 16)[0]
offset = 32
tokens = []
for _ in range(ncmds):
    cmd, cmdsize = struct.unpack_from("<II", data, offset)
    if cmd == 0x2D:  # LC_LINKER_OPTION
        count = struct.unpack_from("<I", data, offset + 8)[0]
        position = offset + 12
        for _ in range(count):
            end = data.index(b"\0", position)
            tokens.append(data[position:end].decode("utf-8"))
            position = end + 1
    offset += cmdsize

# CoreAudioTypes is a header-only framework in the SDK (types live in CoreAudio), so it
# has no .tbd stub for Zig's linker to resolve. Xcode's linker tolerates the autolink
# entry; drop it here for the Zig fallback. Add other header-only frameworks as needed.
header_only_frameworks = {"CoreAudioTypes"}
filtered = []
i = 0
while i < len(tokens):
    token = tokens[i]
    if (token in ("-framework", "-weak_framework")
            and i + 1 < len(tokens)
            and tokens[i + 1] in header_only_frameworks):
        i += 2
        continue
    filtered.append(token)
    i += 1

for token in filtered:
    sys.stdout.write(token + "\n")
PYTHON
}

# swift_build_executable <output> <source.swift> [more sources...]
swift_build_executable() {
    local output="$1"
    shift
    local sources=( "$@" )
    mkdir -p "$(dirname "$output")"

    if [[ "$USE_ZIG" == "0" ]]; then
        local -a sdk_args=()
        if [[ -n "${SDK:-}" ]]; then
            sdk_args=( -sdk "$SDK" )
        fi
        "$SWIFTC" "${sdk_args[@]}" -target "$APPLE_TARGET" \
            -O -whole-module-optimization -Xlinker -dead_strip \
            -o "$output" "${sources[@]}"
        return
    fi

    local object="${output}.o"
    local opts_file="${output}.linkopts"
    echo "    compiling ${#sources[@]} Swift file(s) with $SWIFTC"
    "$SWIFTC" -sdk "$SDK" -target "$APPLE_TARGET" -O -whole-module-optimization \
        -c -o "$object" "${sources[@]}"

    extract_linker_options "$object" "$opts_file"
    local -a link_opts=()
    local option
    while IFS= read -r option; do
        link_opts+=( "$option" )
    done < "$opts_file"

    local -a link_inputs=( "$object" )
    if [[ ${#link_opts[@]} -gt 0 ]]; then
        link_inputs+=( "${link_opts[@]}" )
    fi

    "$ZIG" cc \
        -target "$ZIG_TARGET" \
        -isysroot "$SDK" \
        -L"$SDK/usr/lib" \
        -L"$SDK/usr/lib/swift" \
        -L"$SDK/System/Library/Frameworks" \
        -L"$SWIFT_ROOT/lib/swift/macosx" \
        -F"$SDK/System/Library/Frameworks" \
        -Wl,-dead_strip \
        -Wl,-rpath,/usr/lib/swift \
        -o "$output" \
        "${link_inputs[@]}"

    rm -f "$object" "$opts_file"
}
