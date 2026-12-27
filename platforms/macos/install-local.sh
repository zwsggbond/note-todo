#!/usr/bin/env bash
# Community installation and explicit personal source builds never share a target.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
signer="$here/../../scripts/release/sign_macos.py"
migrate=false
usage() { echo "用法: install-local.sh --from-source 或 install-local.sh [--migrate-signing] [应用路径]" >&2; exit 1; }
if [[ "${1:-}" == --from-source ]]; then
    # Ad-hoc signing checks integrity, not provenance. Never accept a supplied app.
    [[ $# == 1 ]] || usage
    bash "$here/build-swiftpm.sh" --development
    source_app="$here/build/note-todo-dev.app"
    target="$HOME/Applications/note-todo-dev.app"
    bundle_id=com.clipboardnotes.dev
    mkdir -p "$HOME/Applications"
    verify() {
        local plist="$1/Contents/Info.plist"
        codesign --verify --deep --strict -R '=identifier "com.clipboardnotes.dev"' "$1" || return 1
        [[ "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" == "$bundle_id" &&
           "$(plutil -extract SUEnableAutomaticChecks raw -o - "$plist")" == false ]] || return 1
        ! plutil -extract SUFeedURL raw -o - "$plist" >/dev/null 2>&1
    }
else
    if [[ "${1:-}" == --migrate-signing ]]; then migrate=true; shift; fi
    [[ $# -le 1 && "${1:-}" != -* ]] || usage
    source_app="${1:-$here/note-todo.app}"
    target=/Applications/note-todo.app
    bundle_id=com.clipboardnotes.app
    verify() { python3 "$signer" --verify --app "$1"; }
fi

umask 077
verify "$source_app"
[[ ! -L "$target" ]] || { echo "安装位置是符号链接，停止替换。" >&2; exit 1; }
if [[ -e "$target" ]]; then
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$target/Contents/Info.plist")" == "$bundle_id" ]] || exit 1
    if [[ "$migrate" == false ]] && ! verify "$target"; then
        echo "原应用校验失败，已停止替换。请核对安装路径和签名身份。" >&2
        exit 1
    fi
fi

# A PKG installation may be owned by root. Swap within the same parent so
# updating the old bundle's parent directory doesn't require elevated access.
staged="$(mktemp -d "${target%/*}/.note-todo-previous.XXXXXXXX")"
# After a successful swap this path belongs to the previous installation.
staged_id="$(stat -f '%d:%i' "$staged")"
cleanup() {
    if [[ "$(stat -f '%d:%i' "$staged" 2>/dev/null)" == "$staged_id" ]]; then
        rm -rf "$staged"
    fi
}
trap cleanup EXIT
ditto "$source_app" "$staged"
chmod 755 "$staged"
verify "$staged"
# Keep the previous bundle without a second .app name for rollback.
swift - "$staged" "$target" "$bundle_id" <<'SWIFT'
import AppKit
let staged = CommandLine.arguments[1], target = CommandLine.arguments[2], bundleID = CommandLine.arguments[3]
let existing = FileManager.default.fileExists(atPath: target)
let copies = ["com.clipboardnotes.app", "com.clipboardnotes.dev"].flatMap {
    NSRunningApplication.runningApplications(withBundleIdentifier: $0)
}
let running = copies.filter { $0.bundleIdentifier == bundleID && $0.bundleURL?.path == target }
if copies.count != running.count {
    fputs("两个版本共用便签数据库。请先退出其他位置的 note-todo。\n", stderr)
    exit(1)
}
for app in running { _ = app.terminate() }
let deadline = Date().addingTimeInterval(15)
while running.contains(where: { !$0.isTerminated }) {
    if Date() >= deadline {
        fputs("应用尚未正常退出，保留原安装。请先保存草稿并退出。\n", stderr)
        exit(1)
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
if renamex_np(staged, target, existing ? UInt32(RENAME_SWAP) : UInt32(RENAME_EXCL)) != 0 {
    perror("安装失败，保留原安装")
    if !running.isEmpty { NSWorkspace.shared.open(URL(fileURLWithPath: target)) }
    exit(1)
}
SWIFT
if [[ -e "$staged" ]]; then
    echo "上次安装已保留在 $staged"
fi
verify "$target"
echo "已安装到 $target"
open "$target"
