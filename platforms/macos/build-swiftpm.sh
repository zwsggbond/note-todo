#!/bin/bash
# build-swiftpm.sh - 使用 SwiftPM 构建 macOS 应用（无需 Xcode）
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
MACOS_DIR="$SCRIPT_DIR/ClipboardNotesApp"
BUILD_DIR="$MACOS_DIR/.build/release"
SWIFT_BUILD_ARGS=()
if [ -n "${SWIFT_SCRATCH_PATH:-}" ]; then
    [[ "$SWIFT_SCRATCH_PATH" = /* ]] || { echo "SWIFT_SCRATCH_PATH must be absolute" >&2; exit 1; }
    BUILD_DIR="$SWIFT_SCRATCH_PATH/release"
    SWIFT_BUILD_ARGS=(--scratch-path "$SWIFT_SCRATCH_PATH" -Xswiftc -module-cache-path -Xswiftc "$SWIFT_SCRATCH_PATH/ModuleCache")
fi
SIGNER="$PROJECT_ROOT/scripts/release/sign_macos.py"
OUTPUT_APP="$SCRIPT_DIR/note-todo.app"
MODE="${1:---community}"
[[ $# -le 1 ]] || { echo "只接受一个构建模式" >&2; exit 1; }
case "$MODE" in
    --community) python3 "$SIGNER" --check-config ;;
    --adhoc) OUTPUT_APP="$SCRIPT_DIR/build/community/note-todo.app" ;;
    --trusted) : "${APPLE_SIGNING_IDENTITY:?Set a Developer ID Application identity}" ;;
    --development) OUTPUT_APP="$SCRIPT_DIR/build/note-todo-dev.app" ;;
    *) echo "用法: build-swiftpm.sh [--community|--adhoc|--development|--trusted]" >&2; exit 1 ;;
esac

echo "=== note-todo macOS 构建（SwiftPM）==="

# Homebrew's rustup is keg-only on some Macs. Keep this local to the build.
if ! command -v cargo >/dev/null; then
    for dir in "$HOME/.cargo/bin" /opt/homebrew/opt/rustup/bin /usr/local/opt/rustup/bin; do
        if [[ -x "$dir/cargo" ]]; then export PATH="$dir:$PATH"; break; fi
    done
fi

python3 "$PROJECT_ROOT/scripts/release/dependencies.py" macos
python3 "$PROJECT_ROOT/scripts/release/configure.py"

# Swift Build with Command Line Tools can otherwise stamp the deployment target
# as the linked SDK, making AppKit choose its legacy control appearance.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
DEPLOYMENT_TARGET="$(plutil -extract LSMinimumSystemVersion raw -o - "$MACOS_DIR/Resources/Info.plist")"
SWIFT_BUILD_ARGS+=(-Xlinker -platform_version -Xlinker macos -Xlinker "$DEPLOYMENT_TARGET" -Xlinker "$SDK_VERSION")

# 1. 构建 Rust 核心
echo ""
echo "[1/4] 构建 Rust 核心..."
cd "$PROJECT_ROOT/core"
MACOSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" cargo build --locked --release

RUST_LIB="$PROJECT_ROOT/core/target/release/libclipboard_notes_core.a"
if [ ! -f "$RUST_LIB" ]; then
    echo "错误: Rust 静态库未找到"
    exit 1
fi
echo "Rust 库: $(du -h "$RUST_LIB" | cut -f1)"

# 2. 构建 Swift 应用
echo ""
echo "[2/4] 构建 Swift 应用..."
cd "$MACOS_DIR"
swift build -c release "${SWIFT_BUILD_ARGS[@]}"
BUILD_DIR="$(swift build -c release "${SWIFT_BUILD_ARGS[@]}" --show-bin-path)"

BINARY="$BUILD_DIR/ClipboardNotes"
if [ ! -f "$BINARY" ]; then
    echo "错误: 应用二进制未找到"
    exit 1
fi

# Check the linked executable itself, including incremental and scratch builds.
BUILD_INFO="$(xcrun vtool -show-build "$BINARY")"
LINKED_SDK="$(awk '$1 == "sdk" { print $2; exit }' <<< "$BUILD_INFO")"
MIN_OS="$(awk '$1 == "minos" { print $2; exit }' <<< "$BUILD_INFO")"
echo "macOS SDK $LINKED_SDK, minimum $MIN_OS"
if [[ "$LINKED_SDK" != "$SDK_VERSION" || "$MIN_OS" != "$DEPLOYMENT_TARGET" ]]; then
    echo "错误: 期望 macOS SDK $SDK_VERSION，最低系统版本 $DEPLOYMENT_TARGET"
    exit 1
fi

# 3. 仅在临时目录组装，签名失败时保留上次可用的应用。
echo ""
echo "[3/4] 打包应用..."
mkdir -p "$SCRIPT_DIR/build"
STAGE="$(mktemp -d "$SCRIPT_DIR/build/stage.XXXXXXXX")"
trap 'if [[ ! -e "$STAGE/previous.app" ]]; then rm -rf "$STAGE"; fi' EXIT
APP_DIR="$STAGE/$(basename "$OUTPUT_APP")"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp "$BINARY" "$APP_DIR/Contents/MacOS/ClipboardNotes"
cp "$SCRIPT_DIR/ClipboardNotesApp/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable ClipboardNotes" "$APP_DIR/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName note-todo" "$APP_DIR/Contents/Info.plist"
chmod 644 "$APP_DIR/Contents/Info.plist"

# Embed with symlinks and permissions intact; the updater must ship inside the app.
mkdir -p "$APP_DIR/Contents/Frameworks"
rm -rf "$APP_DIR/Contents/Frameworks/Sparkle.framework"
ditto "$PROJECT_ROOT/platforms/vendor/sparkle/Sparkle.framework" "$APP_DIR/Contents/Frameworks/Sparkle.framework"
cp "$PROJECT_ROOT/platforms/vendor/sparkle/LICENSE" "$APP_DIR/Contents/Resources/Sparkle-LICENSE"

# 复制 Rust 库（静态链接则不需要，但保留备用）
# cp "$RUST_LIB" "$APP_DIR/Contents/Resources/"

# 4. 无证书发行包独立输出，不替换日常安装或个人开发包。
echo ""
echo "[4/4] 签名..."
case "$MODE" in
    --community) python3 "$SIGNER" --app "$APP_DIR" ;;
    --adhoc) python3 "$SIGNER" --adhoc --app "$APP_DIR" ;;
    --trusted) python3 "$SIGNER" --app "$APP_DIR" --trusted ;;
    --development)
        plist="$APP_DIR/Contents/Info.plist"
        plutil -replace CFBundleIdentifier -string com.clipboardnotes.dev "$plist"
        plutil -replace CFBundleName -string note-todo-dev "$plist"
        plutil -replace CFBundleDisplayName -string "note-todo 本机版" "$plist"
        plutil -replace SUEnableAutomaticChecks -bool NO "$plist"
        # A source build is updated by rebuilding, never by the release feed.
        plutil -remove SUFeedURL "$plist"
        plutil -remove ReleaseNotesURL "$plist"
        if [[ -e "$PROJECT_ROOT/.git" ]] && revision="$(git -C "$PROJECT_ROOT" describe --always --dirty=+ --match '' 2>/dev/null)"; then
            plutil -insert SourceRevision -string "$revision" "$plist"
        fi
        codesign --force --deep --sign - "$APP_DIR"
        codesign --verify --deep --strict "$APP_DIR"
        echo "独立本机版，不接收发行版更新。重新构建后可能需要重新授权。"
        ;;
esac

mkdir -p "$(dirname "$OUTPUT_APP")"
if [[ -e "$OUTPUT_APP" ]]; then mv "$OUTPUT_APP" "$STAGE/previous.app"; fi
if ! mv "$APP_DIR" "$OUTPUT_APP"; then
    if [[ -e "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$OUTPUT_APP"; fi
    exit 1
fi
rm -rf "$STAGE/previous.app"
APP_DIR="$OUTPUT_APP"

echo ""
echo "=== 构建完成 ==="
echo "应用: $APP_DIR"
echo "大小: $(du -sh "$APP_DIR" | cut -f1)"
echo ""
echo "运行: open '$APP_DIR'"
