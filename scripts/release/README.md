# 版本和更新源

唯一配置是 [config.json](config.json)。`version` 为显示版本，`build` 为递增的更新比较值。首版为 0.0.1，构建号 20012。版本同步覆盖 macOS、Windows（含应用清单）、Rust 核心与浏览器扩展。依赖自身的版本保持原样。

## 选择下载源

`default_source` 默认是 `gitee`，改为 `github` 后执行 `python3 scripts/release/configure.py`，提交生成的版本文件。选择在构建时生效。已安装的程序继续访问其内置清单，两个地址都要维护。当前无运行时自动切换。macOS 本机源码版不启用自动更新。

| 源 | 发布分支 | 更新清单 | 程序包 |
|---|---|---|---|
| Gitee | community | [Windows](https://gitee.com/zwsdmy/note-todo/raw/community/updates/windows.xml) · [Apple 芯片](https://gitee.com/zwsdmy/note-todo/raw/community/updates/macos-arm64.xml) · [Intel](https://gitee.com/zwsdmy/note-todo/raw/community/updates/macos-x86_64.xml) | [Gitee 发行版](https://gitee.com/zwsdmy/note-todo/releases) |
| GitHub | main | [Windows](https://raw.githubusercontent.com/zwsggbond/note-todo/main/updates/github/windows.xml) · [Apple 芯片](https://raw.githubusercontent.com/zwsggbond/note-todo/main/updates/github/macos-arm64.xml) · [Intel](https://raw.githubusercontent.com/zwsggbond/note-todo/main/updates/github/macos-x86_64.xml) | [GitHub Releases](https://github.com/zwsggbond/note-todo/releases) |

在 `sources` 中增加兼容仓库时，填写不含凭据的 HTTPS 仓库根地址 `repository_url`、指向分支根目录的原始文件地址 `raw_root`、独立清单目录 `directory`（如 `updates/mirror`）。仓库需提供 `/releases/download/v<版本>/<文件名>` 下载路径和 `/releases/tag/v<版本>` 说明页。保留已有客户端使用的目录。不要把令牌、私钥或机器专用配置写入仓库。

## 发布顺序

1. 在仓库根目录执行 `python3 scripts/release/manage.py status --online`，检查两站清单、签名密钥和可用构建机。运行 `python3 scripts/release/manage.py next <新版本>`，完善说明并验证各端。提交公开源码，推送同一提交和对应标签。
2. 从干净标签构建。对每个支持的平台分别准备手动下载包和带 Ed25519 签名的更新包。把相同文件和 SHA256SUMS 上传至各发行页。安装包不进入 Git。
3. 两站附件可匿名下载后，执行 `python3 scripts/release/mirrors.py dist/*-setup.exe.json`。有 macOS 时在同一命令中增加对应的应用 ZIP 元数据路径。脚本逐站下载并比对 SHA-256，复核标签、签名和构建号，全部通过才写入清单。不得传入便携 ZIP 或 PKG。未提供更新包的平台保留原清单。
4. 审查并同步 `updates/` 到所有配置的分支，重新运行在线检查。安装器、升级、旧数据保留和原生交互需分别验收。


## macOS 社区包

使用 `bash scripts/release/package_macos.sh`。默认优先使用固定社区证书。缺少匹配身份时，发布脚本会提示并改用临时签名，也可显式设置 `RELEASE_MODE=adhoc`。不需要付费开发者身份。临时签名可能导致升级后需重新授权，不替换日常安装。正式发行仍需原 Ed25519 更新私钥，手动包和更新包必须来自同一份已验证的应用。个人源码版不能用于发行。

打包后分别解开 PKG 和 ZIP，核对架构、标识、可执行权限和应用内容。按架构生成同名更新清单。可用 `python3 tests/release/check_live_feed.py --source gitee --arch arm64` 检查同版无更新，再加 `--host-build 20011 --expected-build 20012` 模拟首版发现，按实际构建号调整。另一站使用 `--source github`，Intel 清单使用 `--arch x86_64`。此检查不安装更新。
