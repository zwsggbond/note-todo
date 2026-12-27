#!/bin/bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT
swiftc "$SCRIPT_DIR/ClipboardNotesApp/Sources/ClipboardNotes/DesktopShortcut.swift" \
    "$SCRIPT_DIR/Tests/DesktopShortcutChecks.swift" -o "$TEST_DIR/DesktopShortcutChecks"
"$TEST_DIR/DesktopShortcutChecks"
