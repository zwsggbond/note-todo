# 首页截图

截图取自 2026-12-21 本地构建的 AppKit 演示窗口，使用与本机安装版相同的最低版本 13.0 和链接 SDK 27.3。背景使用纯深灰蓝色窗口，面板内的渐变由应用绘制。便签面板为标准尺寸 404 × 600 pt，设置页自动展开到 404 × 730 pt。除标注深色的截图外均为浅色外观。

| 文件 | 内容 |
|---|---|
| [notes-only.png](notes-only.png) | 默认关闭剪贴板时的便签页 |
| [notes.png](notes.png) | 双页导航、短首行和卡片底部的排序、换色、复制、编辑及删除按钮 |
| [notes-dark.png](notes-dark.png) | 同一组便签的深色外观 |
| [pinned.png](pinned.png) | 临时固定后，图钉变为实心并显示选中底色 |
| [history.png](history.png) | 320 × 480 pt 下的剪贴板搜索、范围选择、预览与操作栏 |
| [clipboard-settings.png](clipboard-settings.png) | 剪贴板开关、快捷键与采集设置 |
| [panel-settings.png](panel-settings.png) | 边缘唤起、延迟及尺寸设置 |
| [general-settings.png](general-settings.png) | 通用设置、六色主题选择和数据存储 |
| [general-settings-dark.png](general-settings-dark.png) | 通用设置的深色外观 |

演示窗口通过 `initialNotes` 和 `addHistoryItem` 加入示例内容，通过 `storageInfo` 注入示例数据位置，不读取用户数据库或剪贴板。使用进程内临时 UserDefaults 展示启用和关闭剪贴板的状态。首次安装仍默认关闭剪贴板。

维护时用当前生产视图重新生成并逐张检查，确保控件文字清晰、完整，不含私人路径和内容。界面发生变化后同步截图与首页步骤。

## 截图和贴图示例

以下五张图由 `test-capture-ui.sh` 使用 `CAPTURE_SYNTHETIC_OUTPUT` 导出，来自 2026-12-21 本地 AppKit 测试窗口。会议内容由测试程序绘制，未采集用户桌面。

| 文件 | 内容 |
|---|---|
| [capture-actions.png](capture-actions.png) | 框选后的浅色工具栏及主操作 |
| [capture-pin.png](capture-pin.png) | 新贴图的默认边框 |
| [capture-borderless.png](capture-borderless.png) | 同一张贴图右键勾选无边框后的效果 |
| [capture-annotations.png](capture-annotations.png) | 原位编辑选区，展示文字、箭头、矩形、椭圆、对勾、连续序号及两排标注工具 |
| [capture-inline-text.png](capture-inline-text.png) | 原图选字，反向拖选标题中的“周会” |
