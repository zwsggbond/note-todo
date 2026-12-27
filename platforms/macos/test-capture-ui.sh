#!/bin/bash
set -euo pipefail
export PATH="/opt/homebrew/opt/rustup/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SOURCES="$SCRIPT_DIR/ClipboardNotesApp/Sources/ClipboardNotes"
TEMP_DIR="$(mktemp -d)"
trap 'if [[ -f "$TEMP_DIR/CaptureUIChecks" ]]; then unlink "$TEMP_DIR/CaptureUIChecks"; fi; rmdir "$TEMP_DIR"' EXIT
swiftc -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -warnings-as-errors -O \
    -I "$SOURCES/include" -L "$SCRIPT_DIR/../../core/target/release" -lclipboard_notes_core \
    "$SOURCES"/ClipboardHotKey.swift "$SOURCES"/OfflineText.swift \
    "$SOURCES"/Capture*.swift "$SCRIPT_DIR"/Tests/Capture*.swift -o "$TEMP_DIR/CaptureUIChecks"
"$TEMP_DIR/CaptureUIChecks" "$@"
