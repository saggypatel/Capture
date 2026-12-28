#!/bin/bash
# Regenerates Resources/AppIcon.icns and the template MenuBarIcon PNGs.
# Usage: scripts/generate-icons.sh [output-dir] [preview-dir]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/toolchain.sh"

BUILD_DIR="${CAPTURE_BUILD_DIR:-$PROJECT_DIR/build}"
OUTPUT_DIR="${1:-$PROJECT_DIR/Resources}"
PREVIEW_DIR="${2:-$BUILD_DIR/icon-preview}"

GENERATOR_DIR="$BUILD_DIR/tools"
GENERATOR="$GENERATOR_DIR/GenerateIcons"
mkdir -p "$GENERATOR_DIR" "$OUTPUT_DIR"

if [[ ! -x "$GENERATOR" || "$SCRIPT_DIR/GenerateIcons.swift" -nt "$GENERATOR" ]]; then
    echo "==> Building icon generator"
    swift_build_executable "$GENERATOR" "$SCRIPT_DIR/GenerateIcons.swift"
fi

echo "==> Rendering icons into $OUTPUT_DIR"
"$GENERATOR" "$OUTPUT_DIR" "$PREVIEW_DIR"
