#!/bin/bash
# build.sh - macOS 构建脚本

set -e

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$PROJECT_DIR/../.." && pwd)"
BUILD_DIR="$PROJECT_DIR/build"
SIGNER="$PROJECT_ROOT/scripts/release/sign_macos.py"
python3 "$SIGNER" --check-config

echo "=== note-todo macOS 构建 ==="
echo "项目目录: $PROJECT_DIR"
echo "项目根目录: $PROJECT_ROOT"

python3 "$PROJECT_ROOT/scripts/release/dependencies.py" macos
python3 "$PROJECT_ROOT/scripts/release/configure.py"

# 1. 构建 Rust 核心
echo ""
echo "1. 构建 Rust 核心..."
cd "$PROJECT_ROOT/core"
MACOSX_DEPLOYMENT_TARGET=13.0 cargo build --locked --release

RUST_LIB="$PROJECT_ROOT/core/target/release/libclipboard_notes_core.a"
if [ ! -f "$RUST_LIB" ]; then
    echo "错误: Rust 静态库未找到: $RUST_LIB"
    exit 1
fi

echo "Rust 静态库: $RUST_LIB"
ls -lh "$RUST_LIB"

# 2. 创建 Xcode 项目（如果不存在）
echo ""
echo "2. 检查 Xcode 项目..."
XCODEPROJ="$PROJECT_DIR/ClipboardNotes.xcodeproj"
if [ ! -d "$XCODEPROJ" ]; then
    echo "Xcode 项目不存在，需要手动创建或运行 xcodegen"
    echo "请先安装 xcodegen: brew install xcodegen"
    echo "然后运行: cd $PROJECT_DIR && xcodegen"
    exit 1
fi

# 3. 构建应用
echo ""
echo "3. 构建应用..."
cd "$PROJECT_DIR"
xcodebuild -project ClipboardNotes.xcodeproj \
    -scheme ClipboardNotes \
    -configuration Release \
    -derivedDataPath "$BUILD_DIR" \
    build

python3 "$SIGNER" --app "$BUILD_DIR/Build/Products/Release/note-todo.app"

echo ""
echo "=== 构建完成 ==="
echo "应用位置: $BUILD_DIR/Build/Products/Release/note-todo.app"
