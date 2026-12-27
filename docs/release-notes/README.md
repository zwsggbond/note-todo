# note-todo 发行说明

[0.0.1 社区版](0.0.1.md) · [源码标签](https://gitee.com/zwsdmy/note-todo/tree/v0.0.1) · 构建号 20012

## 下载与校验

[Gitee 发行版](https://gitee.com/zwsdmy/note-todo/releases/tag/v0.0.1) 和 [GitHub Releases](https://github.com/zwsggbond/note-todo/releases/tag/v0.0.1) 提供 Windows x64 的[便携 ZIP](https://github.com/zwsggbond/note-todo/releases/download/v0.0.1/note-todo-0.0.1-windows-x64-portable.zip)、[安装程序](https://github.com/zwsggbond/note-todo/releases/download/v0.0.1/note-todo-0.0.1-windows-x64-setup.exe)和[校验清单](https://github.com/zwsggbond/note-todo/releases/download/v0.0.1/SHA256SUMS)。

macOS 13 及以上请按芯片下载 PKG。更新 ZIP 供 Sparkle 使用。校验文件为 [SHA256SUMS-macOS.txt](https://github.com/zwsggbond/note-todo/releases/download/v0.0.1/SHA256SUMS-macOS.txt)。

- **Apple 芯片**　[Gitee PKG](https://gitee.com/zwsdmy/note-todo/releases/download/v0.0.1/note-todo-0.0.1-macos-arm64.pkg) · [Gitee ZIP](https://gitee.com/zwsdmy/note-todo/releases/download/v0.0.1/note-todo-0.0.1-macos-arm64.zip) · [GitHub PKG](https://github.com/zwsggbond/note-todo/releases/download/v0.0.1/note-todo-0.0.1-macos-arm64.pkg) · [GitHub ZIP](https://github.com/zwsggbond/note-todo/releases/download/v0.0.1/note-todo-0.0.1-macos-arm64.zip)
- **Intel**　[Gitee PKG](https://gitee.com/zwsdmy/note-todo/releases/download/v0.0.1/note-todo-0.0.1-macos-x86_64.pkg) · [Gitee ZIP](https://gitee.com/zwsdmy/note-todo/releases/download/v0.0.1/note-todo-0.0.1-macos-x86_64.zip) · [GitHub PKG](https://github.com/zwsggbond/note-todo/releases/download/v0.0.1/note-todo-0.0.1-macos-x86_64.pkg) · [GitHub ZIP](https://github.com/zwsggbond/note-todo/releases/download/v0.0.1/note-todo-0.0.1-macos-x86_64.zip)

应用源码来自首发标签，构建提交为 `9f904c5c6a60830501ab97265d061e4044ed37da`。macOS 包另外使用了后续的无证书签名脚本。下载后可比对以下 SHA-256 值。

```text
7f99d3a21c22147c7d5f51c91651222a7265753d413e02e612896dfa35d8616d  note-todo-0.0.1-windows-x64-setup.exe
fdb93c521771ab7892cbbbbbeb0ab2ef9827b32f85ee17966d964b4559aa78a0  note-todo-0.0.1-windows-x64-portable.zip
ad1428ac7070a9874518168a3f56342f0b152a6ad4a602096e3608d57ab5a4a7  note-todo-0.0.1-macos-arm64.pkg
f7c80a2e2fab2dd5ae4288c97fbc0597b27ba0c73a2d017e7ccc2aa05953536e  note-todo-0.0.1-macos-x86_64.pkg
8b22e04163af652ae4c32f7176ff23facc2b8872f223621250197aea9e0977f9  note-todo-0.0.1-macos-arm64.zip
5664868c8c4cb5be643cc042d3db0b9e96630aa6be12ffb70018eb24d061dfe4  note-todo-0.0.1-macos-x86_64.zip
```

应用内更新包使用 Ed25519 签名。macOS 未经 Apple 公证。Windows 与 Intel Mac 真机运行和完整升级流程尚待验证。
