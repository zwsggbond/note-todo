#!/bin/bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SOURCES="$SCRIPT_DIR/ClipboardNotesApp/Sources/ClipboardNotes"
SPARKLE="$PROJECT_ROOT/platforms/vendor/sparkle"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT
APP="$TEST_DIR/StartupChecks.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks"
ditto "$SPARKLE/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp "$SCRIPT_DIR/ClipboardNotesApp/Resources/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.clipboardnotes.startup-checks' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable StartupChecks' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :SUEnableAutomaticChecks false' "$APP/Contents/Info.plist"
# Call the production entry point after installing the lifecycle assertions.
sed '/^@main$/d' "$SOURCES/ClipboardNotesApp.swift" > "$TEST_DIR/ClipboardNotesApp.swift"
SWIFT_SOURCES=()
for source in "$SOURCES"/*.swift; do
    [[ "$source" == */ClipboardNotesApp.swift ]] || SWIFT_SOURCES+=("$source")
done
swiftc -O -swift-version 6 -I "$SOURCES/include" -F "$SPARKLE" -framework Sparkle \
    -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' \
    -L "$PROJECT_ROOT/core/target/release" -lclipboard_notes_core \
    "${SWIFT_SOURCES[@]}" "$TEST_DIR/ClipboardNotesApp.swift" \
    "$SCRIPT_DIR/Tests/StartupChecks.swift" -o "$APP/Contents/MacOS/StartupChecks"
for mode in edge fixed source; do
    if [[ "$mode" == source ]]; then
        # Mirror the source build without registering the user's actual app ID.
        plutil -remove SUFeedURL "$APP/Contents/Info.plist"
        plutil -insert SourceRevision -string "test123+" "$APP/Contents/Info.plist"
    fi
    TEST_HOME="$TEST_DIR/$mode"
    mkdir -p "$TEST_HOME"
    # Seed in a separate process so fixture generation cannot affect the footprint.
    "$APP/Contents/MacOS/StartupChecks" --seed "$TEST_HOME"
    open -n -W "$APP" --env "CFFIXED_USER_HOME=$TEST_HOME" \
        --stdout "$TEST_HOME/stdout.log" --stderr "$TEST_HOME/stderr.log" --args "$mode" "$@"
    cat "$TEST_HOME/stdout.log" "$TEST_HOME/stderr.log"
    test -f "$TEST_HOME/passed"
done
