# note-todo

**记下临时想法，找回刚复制的内容。**

note-todo 是面向 **macOS 和 Windows** 的本地便签与剪贴板工具。需要时，从菜单栏、系统托盘或屏幕边缘打开；查看资料时，用图钉把面板留在手边。无需注册账号，便签和剪贴板记录保存在本机。

[下载与安装](#下载与安装) · [看图上手](#看图上手) · [数据与更新](#数据与更新) · [从源码构建](#从源码构建) · [反馈问题](https://github.com/zwsggbond/note-todo/issues)

## 可以用它做什么

- **随手记事**：记录会议要点、待办清单、常用文本，支持搜索、编辑、复制和拖动排序。
- **找回复制内容**：按需开启文本与图片剪贴板历史，搜索、收藏或再次复制；随时暂停采集。
- **边看边记**：点击顶部图钉临时固定面板，拖动顶部空白区域调整位置，拖动边缘或四角临时调整大小。
- **按习惯展示**：选择边缘唤起或固定展示，调整位置、展开/收起延迟、面板尺寸和主题。

## 下载与安装

**[0.0.1 社区版](docs/release-notes/0.0.1.md)** 是本系列的首个版本，包含便签、剪贴板历史、滚动截图、贴图标注和离线文字识别。

| 平台 | 获取方式 | 使用说明 |
|---|---|---|
| Windows x64 | [Gitee 便携 ZIP](https://gitee.com/zwsdmy/note-todo/releases/download/v0.0.1/note-todo-0.0.1-windows-x64-portable.zip) · [GitHub 便携 ZIP](https://github.com/zwsggbond/note-todo/releases/download/v0.0.1/note-todo-0.0.1-windows-x64-portable.zip) · [安装程序](https://github.com/zwsggbond/note-todo/releases/download/v0.0.1/note-todo-0.0.1-windows-x64-setup.exe) | 便携版需解压到可写目录，保留 WinSparkle.dll 和 ocr 目录，运行 ClipboardNotes.exe |
| macOS · Apple 芯片 | [Gitee PKG](https://gitee.com/zwsdmy/note-todo/releases/download/v0.0.1/note-todo-0.0.1-macos-arm64.pkg) · [GitHub PKG](https://github.com/zwsggbond/note-todo/releases/download/v0.0.1/note-todo-0.0.1-macos-arm64.pkg) | macOS 13 或更高版本，选择 `arm64` 安装包 |
| macOS · Intel | [Gitee PKG](https://gitee.com/zwsdmy/note-todo/releases/download/v0.0.1/note-todo-0.0.1-macos-x86_64.pkg) · [GitHub PKG](https://github.com/zwsggbond/note-todo/releases/download/v0.0.1/note-todo-0.0.1-macos-x86_64.pkg) | macOS 13 或更高版本，选择 `x86_64` 安装包 |

Mac 社区版使用临时签名，未经 Apple 公证。请先核对 [SHA-256](docs/release-notes/README.md)，确认来源可信。若系统拦截首次安装或启动，可在「系统设置 → 隐私与安全性」中选择「仍要打开」。升级后直接粘贴可能需要重新授权。Mac ZIP 供应用内更新使用。

[Gitee 下载](https://gitee.com/zwsdmy/note-todo/releases/tag/v0.0.1) · [GitHub 发行页](https://github.com/zwsggbond/note-todo/releases/tag/v0.0.1) · [SHA-256 校验值](docs/release-notes/README.md)

首次安装 Windows 便携版时请解压完整目录。已有版本的用户请先备份数据，退出旧程序，保留数据库和路径配置。旧发行包已撤回，请手动安装 0.0.1。

## 看图上手

以下为 **macOS 原生界面** 的演示截图。设置页中的版本号来自早期开发构建，首发版本以发行页为准。[截图来源](docs/images/README.md)

[默认便签页](docs/images/notes-only.png) · [深色外观](docs/images/notes-dark.png) · [窄窗口剪贴板](docs/images/history.png)

### 1. 记便签，需要时留在桌面上

| 便签列表 | 图钉固定 |
|---|---|
| <img src="docs/images/notes.png" alt="便签列表：示例便签、搜索栏、新建按钮和卡片操作" width="320"> | <img src="docs/images/pinned.png" alt="固定后的便签面板：顶部图钉处于选中状态" width="320"> |

1. 打开面板，点击搜索框旁的 **＋ 新建**。第一行写短标题，换行写正文，保存后首行会自动加粗。
2. 点击便签底部的 **铅笔** 直接编辑，按 **⌘Return**（Windows 为 **Ctrl+Enter**）保存。旁边的复制按钮可复制全文。点调色盘切换黄、蓝、绿、粉四种纸色，新便签默认黄色。删除需在 3 秒内点两次垃圾桶。
3. 拖动便签左下角的四点手柄调整顺序。按 **⌘F**（Windows 为 **Ctrl+F**）搜索，清空搜索后即可继续排序。
4. 需要对照资料时，点击右上方 **图钉**。固定后鼠标离开不会自动收起，可拖动顶部空白区域移动面板。

**图钉是临时固定**：取消固定后恢复原自动收起规则；隐藏面板后，固定状态和拖动位置重置，再次边缘唤起会回到设置的位置。它与下面的“固定展示”不是同一项设置。

### 2. 开启剪贴板，选择合适的展示方式

| 剪贴板设置 | 面板设置 |
|---|---|
| <img src="docs/images/clipboard-settings.png" alt="剪贴板设置：启用开关、全局快捷键、暂停采集和历史保留上限" width="320"> | <img src="docs/images/panel-settings.png" alt="面板设置：边缘唤起、触发位置、展开收起延迟和面板尺寸" width="320"> |

**使用剪贴板历史**

1. 点击齿轮进入“设置 → 剪贴板”，打开“启用剪贴板”。首次使用默认关闭，截图展示的是已开启状态。
2. 复制文本或图片后，切换到面板顶部“剪贴板”查看历史，并按需搜索、收藏或再次复制。收藏项仅在“收藏”中显示，取消收藏后回到“全部”；搜索遵循当前列表范围。
3. 想更快打开时，启用全局快捷键，录制组合键后点击“应用”。不希望继续记录时，打开“暂停剪贴板采集”。

关闭剪贴板功能会保留已有历史和收藏。“清空剪贴板历史”会删除历史内容，但不删除收藏或便签。macOS 跨应用直接粘贴需要辅助功能授权，仅复制到系统剪贴板不需要该权限。

**设置面板展示**

- **边缘唤起**：在“设置 → 面板”选择触发位置，将鼠标停留在对应屏幕边缘或角落打开面板；支持八个位置。
- **固定展示**：改为固定展示后，启动时在选定位置显示面板；支持含屏幕中央在内的九个位置，并停用边缘唤起和自动收起。
- **尺寸与延迟**：选择尺寸预设或输入宽高。展开/收起延迟支持 `0.00–10.00` 秒，默认分别为 `0.18` / `0.30` 秒；全屏保护开启时，展开至少等待 `0.45` 秒。

在 **设置 → 通用** 中选择 **海蓝**，即可使用晴空玻璃。浅色外观从蓝色过渡到粉橙和淡紫，深色外观自动降低亮度。Mac 会透出少量背景色，开启「降低透明度」或「增强对比度」时使用实色。

标准尺寸下，打开设置会临时增高面板，返回后恢复。自定义尺寸和临时固定的面板保持原大小。在通用页还可以设置登录启动、桌面快捷方式、数据位置和自动检查更新。全局快捷键和登录启动默认关闭。

[通用设置](docs/images/general-settings.png) · [通用设置的深色外观](docs/images/general-settings-dark.png)

### 截图、贴图与离线文字识别

点击主面板顶部的取景框，或右键菜单栏、托盘图标选择区域、窗口、全屏截图。Mac 截图需单独允许录屏。若已授权仍提示，点「在访达中显示应用」核对当前副本，再检查系统设置里的屏幕录制权限。只识别图片文件或剪贴板图片无需开启屏幕采集。

可以直接截取 note-todo 自己的便签、剪贴板、设置和桌面贴图。点击取景框后，拖动框选，或单击要截的窗口，再点 **复制** 或按 **⌘C**（Windows 为 **Ctrl+C**）。即使关闭历史采集也能复制。超过 1600 万像素或 PNG 大于 20 MiB 的截图仍可复制，但不会加入历史。

在 **设置 → 截图** 中修改快捷键。Mac 直接点对应行的按键，Windows 先从下拉框选择动作。按下新组合，点「应用」，再确认该项开关已打开。你可以单独关闭或恢复每一项。冲突时保留原键，切换版本时沿用以前的截图和识字配置。

9 个全局快捷键默认关闭，支持直接录制单个按键或组合键。录制时再次点按录制框可取消。全局单键会占用其他应用中的同一按键，建议选择不常用的功能键。系统保留或已被占用的键可能无法注册。以下为预设组合。

| 操作 | macOS 预设 | Windows 预设 |
|---|---|---|
| 截图 | ⌃⌥S | Ctrl+Alt+S |
| 框选后直接提取文字 | ⌃⌥T | Ctrl+Alt+T |
| 窗口截图 | ⌃⌥W | Ctrl+Alt+W |
| 全屏截图 | ⌃⌥F | Ctrl+Alt+F |
| 框选后开始长截图 | ⌃⌥L | Ctrl+Alt+L |
| 框选后贴到桌面 | ⌃⌥P | Ctrl+Alt+P |
| 识别剪贴板图片 | ⌃⌥I | Ctrl+Alt+I |
| 识别图片文件 | ⌃⌥O | Ctrl+Alt+O |
| 剪贴板贴图 | ⌃⌥B | Ctrl+Alt+B |

截图窗口内另有 25 个可配置键位，支持单键和组合键。下表中斜线分隔的两个键位可以各自修改。全局和局部可共用同一个单键。比如将区域截图设为 P，首次按 P 启动截图，框选后再按 P 就能贴图。切换到其他应用后，局部按键不接管正常输入。

| 场景 | 默认按键（Mac 用 ⌘，Windows 用 Ctrl） |
|---|---|
| 选择范围 | A 框选，W 选窗口，空格切换两种模式，F / ⌘A 全屏 |
| 处理图片 | L 长截图，P 贴图，T 提取文字，⌘S 保存，⌘C / 回车复制 |
| 取消或关闭 | Esc / ⌘W |
| 长截图控制窗口 | 空格暂停或继续，⌘Z 撤回，回车完成 |
| 标注 | B 画笔，H 荧光笔，M 马赛克，⌘Z 撤回，⌘⇧Z 重做。文字输入时回车确认、Esc 放弃输入 |
| 贴图和预览 | 空格开始标注。再按一次，贴图应用修改，预览收起画笔 |
| 缩放 | = / Shift+= 放大，减号缩小，0 适应窗口 |

- **截图后**，按回车复制，按 P 贴到桌面，按 T 提取文字。也可通过工具条保存 PNG。Esc 取消。[查看选区工具栏](docs/images/capture-actions.png)
- **剪贴板贴图**。复制图片或纯文字后，从菜单栏或托盘选择「剪贴板贴图」。图片优先，纯文字显示为白底文字卡。无需打开历史采集或授予录屏权限。
- **切换贴图边框**。新贴图在原位置显示蓝色细框。右键勾选「无边框」后，边框和悬停提示都会隐藏，没有阴影或常驻工具栏。再次右键取消勾选即可恢复。每张贴图独立选择，下一张默认有框。[默认效果](docs/images/capture-pin.png) · [无边框效果](docs/images/capture-borderless.png)
- **添加标注**。框选后点「标注」，工具栏贴着选区显示。上排选择矩形、椭圆、直线、箭头、画笔、荧光笔、马赛克、橡皮擦、文字、对勾、叉号或序号。下排点选八种颜色和三档粗细。荧光笔默认半透明黄色，马赛克拖出矩形，橡皮擦沿笔迹恢复原图。文字单击输入，回车确认。对勾、叉号、连续序号单击放置。复制和保存 PNG 时按原分辨率合成。
- **修改已有贴图**。点击贴图按空格，或右键选「标注」。直接在原位置绘制，点「应用」或再按空格确认，Esc 取消本次编辑。位置、缩放、不透明度和边框选择保持不变。再次编辑可撤回之前的标注，关闭贴图或退出应用后清除记录。
- **移动和缩放**。贴图默认按原尺寸显示，超过屏幕时先缩小。拖动可移动，方向键微调 1 像素，按住 Shift 微调 10 像素。滚轮围绕指针缩放，中键恢复原始大小，按住 Shift 双击可在缩略图和原大小之间切换。双击或按 Esc 关闭，退出应用后不恢复。
- **调整不透明度**。右键选择，或在贴图上按住 ⌘（Windows 用 Ctrl）滚动，每次调整 5%，范围为 10% 到 100%。边框、不透明度和缩放只影响显示，复制、保存和识别均使用原分辨率图片。
- **滚动截图**时框选区域，按 L，在正文上缓慢向下滚动。选区可以包含固定侧栏，识别到菜单之间或下方的空白时会自动延展空白，避免重复菜单。侧栏会变化或多个区域独立滚动时，建议只框正文。预览停止增长时向上回滚一点，再向下滚动。可撤回最近一段，点击完成后可保存、贴图或识别。长图最多 3200 万像素。
- **原图选字**。框选后点「原图选字」，直接在选区里拖选，可跨行、反向拖选或双击选择一块文字。按 ⌘C（Windows 用 Ctrl+C）或点「复制选中」。没有选区时复制全部文字。复制后可继续选字，点返回或按 Esc 恢复截图工具栏。[查看选字示例](docs/images/capture-inline-text.png)
- **提取文字**。点「提取文字」或按 T，单独的窗口会列出全部识别文字，可直接编辑、复制或转成便签草稿。也可以从贴图、图片历史卡片、文件或当前剪贴板启动。原图选字已完成时会复用结果。
- 两种操作都在本机按需识别，首次加载可能需要等待。Windows 按图像估算文字位置，复杂背景可能有偏差，无法定位时可复制全文。开启历史且未暂停时，主动复制的内容会按现有策略记录。
- **网页整页截图**可另行加载[可选的 Chrome / Edge 扩展](browser-extension/README.md)，一键自动滚动并恢复位置。扩展快捷键在 `chrome://extensions/shortcuts` 或 `edge://extensions/shortcuts` 里修改。复制预览图片或保存 PNG 后，从桌面端菜单提取文字。

![macOS 截图标注示例，文字和箭头指向会议时间，椭圆和编号标出议程](docs/images/capture-annotations.png)

Mac 调用系统内置的 Vision，Windows 随包提供 RapidOcrOnnx 和中英文小模型。两端都无需另装 Python 或下载模型。首次识别可能需要数十秒，长图分块处理。

## 数据与更新

- **数据在本机**：便签、剪贴板历史和图片本地保存，当前没有云同步或账号服务。备份或迁移前，请先确认设置中显示的实际数据路径。
- **采集由你决定**：剪贴板历史可能包含敏感内容，可暂停采集或清理历史；分享截图和日志前请检查其中的内容。
- **更新可控制**：Windows 发行版默认每天从 Gitee 检查新版，构建时也可在[仓库配置](scripts/release/README.md)中选择 GitHub，可在设置中关闭自动检查，也可随时手动“检查更新”。更新包使用 Ed25519 验签，客户端不包含发布令牌或签名私钥。

## 从源码构建

原生版采用 **Rust + SQLite 共享核心、Swift / AppKit macOS 界面、C++ / Win32 Windows 界面**。当前源码不依赖 Wails、Electron 或 Tauri。

```sh
git clone https://github.com/zwsggbond/note-todo.git
cd note-todo
```

### macOS

**从源码在自己的 Mac 上运行**。准备 Rust、Swift 6 工具链和 Python 3.9+。退出其他版本的 note-todo，在源码目录执行以下命令。无需下载证书、私钥或加入 Apple 开发者计划。

```sh
bash platforms/macos/install-local.sh --from-source
```

脚本构建、校验并启动 `~/Applications/note-todo-dev.app`。本机版使用独立的应用标识和偏好设置，与发行版共用便签和剪贴板数据库。切换前请备份数据，避免同时运行两个版本。macOS 可能要求重新授予录屏或直接粘贴权限。

本机版不接收发行版更新。拉取最新源码后重新执行上面的命令即可更新。在「设置 → 通用 → 本机源码版」中查看版本和 Git 提交，`+` 表示构建时有本地修改。仅编译测试可运行 `bash platforms/macos/build-swiftpm.sh --development`，产物位于 `platforms/macos/build/note-todo-dev.app`。

### Windows x64

准备 Visual Studio 2022 C++ 构建工具、Windows SDK、CMake 3.24+、Rust 和 Python 3.9+，在 PowerShell 中执行：

```powershell
rustup target add x86_64-pc-windows-msvc
./platforms/windows/build.ps1
```

输出目录：`platforms/windows/build/Release/`。运行时请保留 `ClipboardNotes.exe`、`WinSparkle.dll` 和整个 `ocr/` 文件夹，分发时一并携带许可文件；不要只复制 EXE。

## 项目导航

| 路径 | 内容 |
|---|---|
| `core/` | Rust 数据核心与 SQLite 存储 |
| `platforms/macos/` | macOS 原生应用及构建入口 |
| `platforms/windows/` | Windows 原生应用、安装器和测试 |
| `scripts/release/` | 版本配置、打包和更新签名工具 |
| `updates/` | 按系统与架构区分的客户端更新清单 |
| [发行说明](docs/release-notes/README.md) | 版本状态、下载文件说明与维护约定 |

发现问题时，请在 [Issues](https://github.com/zwsggbond/note-todo/issues) 中附上应用版本、系统版本、处理器架构和复现步骤；截图或日志请先去除私人便签、剪贴板内容和凭据。
