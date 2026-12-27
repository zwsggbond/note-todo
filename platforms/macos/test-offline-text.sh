#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
swiftc -O -swift-version 6 ClipboardNotesApp/Sources/ClipboardNotes/OfflineText.swift \
    Tests/OfflineTextChecks.swift -o "$temp/OfflineTextChecks"
"$temp/OfflineTextChecks" "$@"
