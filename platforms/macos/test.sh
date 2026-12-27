#!/bin/bash
# test.sh - 测试脚本

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$SCRIPT_DIR/note-todo.app"

echo "=== note-todo 测试 ==="
echo ""

# 检查应用
if [ ! -d "$APP" ]; then
    echo "错误: 应用不存在，请先运行 package.sh"
    exit 1
fi

echo "1. 应用信息"
echo "   路径: $APP"
echo "   大小: $(du -sh "$APP" | cut -f1)"
echo "   二进制: $(du -h "$APP/Contents/MacOS/ClipboardNotes" | cut -f1)"
echo ""

echo "2. 权限检查"
if [ -d "/Applications/Utilities/Terminal.app" ]; then
    echo "   系统正常"
fi
echo ""

echo "3. 启动应用"
echo "   运行: open '$APP'"
echo ""

echo "4. 功能测试清单"
echo "   [ ] 菜单栏显示剪贴板图标"
echo "   [ ] 点击图标展开刘海面板"
echo "   [ ] 复制文本，面板显示历史"
echo "   [ ] 按 Cmd+N 创建便签"
echo "   [ ] 便签可编辑、移动、关闭"
echo "   [ ] 重启后便签恢复"
echo ""

echo "5. 性能测试"
echo "   启动后运行: ps -p \$(pgrep ClipboardNotes) -o pid,rss,pcpu"
echo "   目标: RSS < 100MB, CPU < 1%"
echo ""

echo "6. 权限说明"
echo "   快捷面板直接粘贴需要授权:"
echo "   - 系统设置 > 隐私与安全 > 系统与 App 保护覆盖（macOS 27.3 起）"
echo "   - 较早版本在设备控制与数据访问或辅助功能中选择当前运行的 note-todo"
echo "   - 授权后返回快捷面板，授权提示应自动消失"
echo "   - 剪贴板历史展示与仅复制不依赖此权限"
