#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sources=ClipboardNotesApp/Sources/ClipboardNotes
sparkle="$(cd ../vendor/sparkle && pwd)"
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
files=()
for file in "$sources"/*.swift; do
    [[ "$file" == */ClipboardNotesApp.swift ]] || files+=("$file")
done
swiftc -swift-version 6 -I "$sources/include" -F "$sparkle" -framework Sparkle \
    -Xlinker -rpath -Xlinker "$sparkle" -L ../../core/target/release -lclipboard_notes_core \
    "${files[@]}" Tests/ExtractionFlowChecks.swift -o "$temp/ExtractionFlowChecks"
mkdir "$temp/home"
CFFIXED_USER_HOME="$temp/home" "$temp/ExtractionFlowChecks"
