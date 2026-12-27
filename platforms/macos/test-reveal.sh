#!/bin/bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SOURCES="$SCRIPT_DIR/ClipboardNotesApp/Sources/ClipboardNotes"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT
swiftc "$SOURCES/Theme.swift" "$SOURCES/Settings.swift" "$SOURCES/ClipboardHotKey.swift" "$SOURCES/CaptureShortcuts.swift" \
    "$SCRIPT_DIR/Tests/RevealChecks.swift" -o "$TEST_DIR/RevealChecks"
"$TEST_DIR/RevealChecks"
