#!/usr/bin/env bash
# Optional macOS/Linux build check. Does not replace Windows runtime validation.
set -euo pipefail
platform_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$platform_dir/../.." && pwd)"
out="$platform_dir/build/cross"
mkdir -p "$out"
python3 "$repo_root/scripts/release/dependencies.py" windows
python3 "$repo_root/scripts/release/windows_ocr.py" "$out/ocr"
python3 "$repo_root/scripts/release/configure.py"
winsparkle="$repo_root/platforms/vendor/winsparkle/WinSparkle-0.9.4"
python3 - "$platform_dir/src/updater.h" "$out/winsparkle.def" <<'PYDEF'
import pathlib,re,sys
names=sorted(set(re.findall(r'win_sparkle_[a-z_]+(?=\()',pathlib.Path(sys.argv[1]).read_text())))
pathlib.Path(sys.argv[2]).write_text('LIBRARY WinSparkle.dll\nEXPORTS\n'+'\n'.join(names)+'\n')
PYDEF
x86_64-w64-mingw32-dlltool -d "$out/winsparkle.def" -l "$out/libwinsparkle.a"
cp "$winsparkle/x64/Release/WinSparkle.dll" "$out/"
cp "$winsparkle/COPYING" "$out/WinSparkle-LICENSE"
for tool in rustup x86_64-w64-mingw32-gcc x86_64-w64-mingw32-g++ x86_64-w64-mingw32-windres; do
    command -v "$tool" >/dev/null || { echo "Missing tool: $tool" >&2; exit 1; }
done
rustup target add --toolchain stable x86_64-pc-windows-gnu
CARGO_TARGET_DIR="$repo_root/core/target" \
RUSTC="$(rustup which --toolchain stable rustc)" \
CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER=x86_64-w64-mingw32-gcc \
CC_x86_64_pc_windows_gnu=x86_64-w64-mingw32-gcc \
AR_x86_64_pc_windows_gnu=x86_64-w64-mingw32-ar \
    rustup run stable cargo build --locked --release --target x86_64-pc-windows-gnu --manifest-path "$repo_root/core/Cargo.toml"
x86_64-w64-mingw32-windres -I "$platform_dir" "$platform_dir/app.rc" "$out/app.o"
x86_64-w64-mingw32-g++ -std=c++17 -O2 -Wall -Wextra -Wpedantic -Werror \
    -DUNICODE -D_UNICODE -D_WIN32_WINNT=0x0A00 -DWINVER=0x0A00 \
    -I "$repo_root/include" -I "$winsparkle/include" "$platform_dir/src/main.cpp" "$out/app.o" \
    "$repo_root/core/target/x86_64-pc-windows-gnu/release/libclipboard_notes_core.a" \
    "$out/libwinsparkle.a" \
    -municode -mwindows -s -static -static-libgcc -static-libstdc++ \
    -luser32 -lgdi32 -lshell32 -lole32 -luuid -ladvapi32 -luserenv -lws2_32 -lbcrypt -lntdll -lgdiplus -lcomctl32 -ldwmapi -lcrypt32 -limm32 -lshcore \
    -o "$out/ClipboardNotes.exe"
echo "Built: $out/ClipboardNotes.exe (not runtime-tested)"
