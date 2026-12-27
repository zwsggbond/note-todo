# note-todo 整页截图

可选的 Chrome / Edge 扩展。单独安装，一次点击从页首滚动到页尾，再回到原来的阅读位置。截图可以单独保存，也可以交给桌面端做本地文字识别。无需编译、账号或本地服务。

## 安装与快捷键

1. 将整个 `browser-extension` 目录保存在固定位置，确认里面有 `manifest.json`。使用较新的桌面版 Chrome 或 Edge（Chromium 109 及以上）。
2. 在 Chrome 地址栏打开 `chrome://extensions/`，或在 Edge 打开 `edge://extensions/`。开启「开发者模式」，选择「加载已解压的扩展程序」，选中 **browser-extension 目录本身**。
3. 在工具栏的扩展菜单里固定「note-todo 整页截图」。若浏览器提供网站访问范围设置，保留「点击时」即可。
4. 默认建议使用 Windows 的 `Ctrl+Shift+Y` 或 macOS 的 `⌘⇧Y`。快捷键冲突或想改键时，打开 `chrome://extensions/shortcuts` 或 `edge://extensions/shortcuts`，为本扩展的「激活扩展程序」设置组合键。它在浏览器中生效，与桌面截图快捷键独立。

目录更新后到扩展管理页点击「重新加载」。不需要时可停用或移除，桌面应用不依赖这个扩展。

## 截取和提取文字

- 打开普通 HTTP / HTTPS 网页，等图片与版面稳定后，点击扩展图标或按快捷键。工具栏数字显示当前截取的屏次，悬停可见进度。请保持当前标签页、窗口尺寸和缩放不变，避免手动滚动。
- 再次点击、再按快捷键或在页面中按 Esc 可以取消。切换标签页、导航或页面尺寸变化会中止。图标出现 **!** 时，悬停查看原因。若暂停后仍不适合自动滚动，可改用桌面端的区域滚动截图。
- 成功后会打开本地预览。切换「原始尺寸 / 适合宽度」检查拼接，点击「下载 PNG」保存，或点「复制图片」写入系统剪贴板。长页显示分段序号，左右箭头切换，每次操作只处理当前一张。出现截断提示时只保留了页面开头，不能当作整页。
- 在支持 OCR 的 note-todo 桌面版中打开下载的 PNG，或复制预览图片后右键菜单栏或托盘图标，选择识别当前剪贴板图片。无需开启历史采集。识别及转便签在桌面端完成。多张图片请按序逐张处理。
- **先保存再关闭。** 预览页刷新、关闭或浏览器回收页面后无法恢复。扩展不会自动写入剪贴板、读取剪贴板或建立截图库。手动复制或下载的内容可能留在系统剪贴板、剪贴板历史或下载目录中。

## 权限与边界

只请求 [activeTab](https://developer.chrome.com/docs/extensions/develop/concepts/activeTab) 和 [scripting](https://developer.chrome.com/docs/extensions/reference/api/scripting)。工具栏操作和浏览器快捷键共用一个入口，只在用户触发后访问当前顶层文档。通过浏览器的[可见区域截图接口](https://developer.chrome.com/docs/extensions/reference/api/tabs#method-captureVisibleTab)逐屏取图，扩展在本机拼接，按需运行。没有全站常驻脚本、调试器权限、远程识别、上传或本机通信接口。滚动仍会触发网页本身的加载、统计和交互行为。导出前请检查画面中的敏感内容。

- 支持顶层文档的纵向和横向滚动。自动临时关闭平滑滚动、滚动吸附与滚动锚定。常见固定元素只在相应边缘显示一次，吸顶元素按文档流显示。结束时恢复位置和样式，页面端另有超时清理。
- 浏览器内部页、扩展商店、内置 PDF 阅读器和受策略限制的页面可能无法访问。嵌套滚动框、iframe、虚拟列表、无限加载、视频、动画、浮层及复杂吸顶布局可能只截取可见部分或出现缺失、重复。自动滚动不会展开折叠内容或绕过访问限制。
- 相邻取图至少间隔 550 毫秒。每次最多 60 屏、8 张、6400 万输出像素、48 MiB PNG 总量，60 秒后不再开始下一屏。宽度超过 16384 CSS 像素、单屏超过 1600 万像素或元素过多时停止。达到容量上限且已有完整分段时，预览会标明截断。
- 按实际截图比例取样。高分屏长页会适度降低输出倍率，超长页面按行分段。每张最多 1600 万像素，单边最多 16384 像素。超过 20 MiB 的单张 PNG 只提供下载。桌面端还会按自己的解码和存储上限检查图片。
- 一次只合成一张画布并解码一屏，绘制后释放该屏位图，分段编码后释放画布。单张 1600 万像素的 RGBA 像素区约 61 MiB。编码、输入帧、浏览器渲染和预览会另占内存，这个数字不能作为浏览器进程的峰值。

## 开发验证

从仓库根目录运行纯算法和权限测试，无第三方依赖。

```sh
node --test browser-extension/tests/plan.test.mjs
```

真实浏览器测试使用可执行的 Chrome / Chrome for Testing 和仅测试用的 Puppeteer。示例适用于 macOS、Node.js 24 及以上。浏览器需要支持 Puppeteer 的扩展安装和操作接口。其他平台将 `CHROME_PATH` 改成本机可执行文件路径。

```sh
(
  set -e
  qa="$(mktemp -d)"
  trap 'rm -rf "$qa"' EXIT
  npm install --prefix "$qa" --ignore-scripts --no-audit --no-fund --no-save puppeteer-core@26.3.0
  export NODE_PATH="$qa/node_modules"
  export CHROME_PATH="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  node browser-extension/tests/chrome.mjs
)
```

测试以临时配置启动无头浏览器，直接加载原始扩展，并在浏览器内拦截请求返回生成的测试页。它不会连接现有浏览器或启动本地服务器。验证真实工具栏动作、逐行像素、横向溢出、位置与样式恢复、分段、取消与实际 PNG 下载。复制测试拦截写入调用并检查 PNG 数据，避免改写系统剪贴板。临时浏览器和下载目录在结束时清理。

macOS / Linux 下可在上述命令中使用 `MEASURE_RSS=1 node browser-extension/tests/chrome.mjs`。在 17000 CSS 像素高的测试页，从触发截图到首张预览加载完成，每 200 毫秒采样一次隔离浏览器进程树的 RSS。合计值包含网页、预览和浏览器本身，也可能重复计入共享页，不能据此推算扩展独占内存或桌面 OCR 内存。
