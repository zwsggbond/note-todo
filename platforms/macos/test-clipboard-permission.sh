#!/bin/bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SOURCES="$SCRIPT_DIR/ClipboardNotesApp/Sources/ClipboardNotes"
SPARKLE="$PROJECT_ROOT/platforms/vendor/sparkle"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT
SWIFT_SOURCES=()
for source in "$SOURCES"/*.swift; do
    [[ "$source" == */ClipboardNotesApp.swift ]] || SWIFT_SOURCES+=("$source")
done
swiftc -swift-version 6 -I "$SOURCES/include" -F "$SPARKLE" -framework Sparkle \
    -Xlinker -rpath -Xlinker "$SPARKLE" \
    -L "$PROJECT_ROOT/core/target/release" -lclipboard_notes_core \
    "${SWIFT_SOURCES[@]}" "$SCRIPT_DIR/Tests/ClipboardPermissionChecks.swift" \
    -o "$TEST_DIR/ClipboardPermissionChecks"
"$TEST_DIR/ClipboardPermissionChecks"
