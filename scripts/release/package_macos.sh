#!/usr/bin/env bash
# Community builds are the default; RELEASE_MODE=trusted opts into Developer ID/notarization.
set -euo pipefail
umask 022
root="$(cd "$(dirname "$0")/../.." && pwd)"
mode="${RELEASE_MODE:-community}"
[[ "$mode" == community || "$mode" == adhoc || "$mode" == trusted ]] || { echo "Invalid RELEASE_MODE" >&2; exit 1; }
if [[ "$mode" == community ]] && ! python3 "$root/scripts/release/sign_macos.py" --check-config; then
    echo "固定签名身份不可用。社区发行使用临时签名，升级后可能需要重新授权辅助功能。" >&2
    mode=adhoc
fi
if [[ "$mode" == trusted ]]; then
    : "${APPLE_SIGNING_IDENTITY:?Set APPLE_SIGNING_IDENTITY to your Developer ID Application identity}"
    : "${APPLE_NOTARY_PROFILE:?Set APPLE_NOTARY_PROFILE to a notarytool keychain profile}"
fi
: "${UPDATE_SIGNING_KEY_FILE:?Set UPDATE_SIGNING_KEY_FILE to the private Ed25519 seed file}"
bash "$root/platforms/macos/build-swiftpm.sh" "--$mode"
app="$root/platforms/macos/note-todo.app"
mkdir -p "$root/dist"
prepare_mode=--community
if [[ "$mode" == community ]]; then
    python3 "$root/scripts/release/sign_macos.py" --verify --app "$app"
elif [[ "$mode" == adhoc ]]; then
    app="$root/platforms/macos/build/community/note-todo.app"
    python3 "$root/scripts/release/sign_macos.py" --adhoc --verify --app "$app"
fi
if [[ "$mode" == trusted ]]; then
    mkdir -p "$root/dist"
    notary_zip="$root/dist/notarization.zip"
    ditto -c -k --keepParent "$app" "$notary_zip"
    xcrun notarytool submit "$notary_zip" --keychain-profile "$APPLE_NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute "$app"
    rm "$notary_zip"
    prepare_mode=--platform-signed
fi
codesign --verify --deep --strict "$app"
version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$root/scripts/release/config.json")"
arch="$(lipo -archs "$app/Contents/MacOS/ClipboardNotes")"
[[ "$arch" == arm64 || "$arch" == x86_64 ]] || { echo "Unexpected release architecture" >&2; exit 1; }
archive="$root/dist/note-todo-$version-macos-$arch.zip"
ditto -c -k --keepParent "$app" "$archive"
python3 "$root/scripts/release/prepare.py" --platform "macos-$arch" --artifact "$archive" "$prepare_mode"

# Manual installation uses PKG; keep ZIP for the existing Sparkle upgrade path.
python3 "$root/scripts/release/package_macos_pkg.py" "--$mode"
python3 "$root/scripts/release/prepare.py" --platform "macos-$arch" --artifact "$root/dist/note-todo-$version-macos-$arch.pkg" --community --download-only
