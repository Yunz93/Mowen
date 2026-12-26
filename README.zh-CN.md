# 墨问 · Mowen

**[Pi](https://github.com/earendil-works/pi) 的原生 macOS 客户端。** 在同一个窗口里和 Pi 讨论项目、检查代码差异、运行测试，随时预览本地页面。

[English](README.md) · [使用指南](docs/USAGE.zh-CN.md) · [开发指南](docs/README.md) · [更新记录](CHANGELOG.md) · [MIT 许可证](LICENSE)

[![SwiftUI 和 Rust 持续集成](https://github.com/Yunz93/Mowen/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Yunz93/Mowen/actions/workflows/ci.yml)
![macOS 14 及以上](https://img.shields.io/badge/macOS-14%2B-252525)
![Apple 芯片和 Intel](https://img.shields.io/badge/Mac-Apple_silicon_%C2%B7_Intel-226e63)

<img src="docs/images/mowen-cover-zh-CN.webp" alt="墨问，使用 SwiftUI 和 Rust 构建的 Pi Agent Mac 原生客户端，展示对话窗口和模型配置面板" width="100%">

墨问使用 SwiftUI 构建界面，Rust 管理会话和本地进程。应用内置固定版本的 Pi 和 Node.js，随应用一起更新，保留你已有的命令行环境。界面支持简体中文和英文。

## 快速开始

[下载通用版 DMG](https://github.com/Yunz93/Mowen/releases/latest) · [观看演示](https://mowen.yunz93.dev/) · [下载宣传片（1080p）](https://github.com/Yunz93/Mowen/releases/download/v1.0.1/Mowen-Pi-Agent-Mac-v1.0.1.mp4)

### 在 macOS 14 及以上版本安装 v1.0.2

应用和磁盘映像均已使用 Developer ID 签名，**未经 Apple 公证**。如果系统报告恶意软件、应用已损坏，或自动将墨问移入废纸篓，请停止安装并[核对 Apple 的提示说明](https://support.apple.com/zh-cn/102445)。

请先查看[安装脚本](scripts/install-macos.sh)，再在「终端」中执行以下命令。脚本校验摘要和签名后，仅移除安装包副本和应用的下载隔离标记，将墨问安装到 `~/Applications` 并自动启动。无需 sudo，不覆盖已有应用。

```bash
(for h in mowen blog; do s=$(curl -qfsLm20 https://$h.yunz93.dev/mw) && exec /bin/bash -c "$s"; done)
```

若官网返回 403 或超时，命令会切换至备用地址，跳转到 [GitHub 上的同版本脚本](https://raw.githubusercontent.com/Yunz93/Mowen/v1.0.2/scripts/install-macos.sh)。安装后暂不启动时，将 `exec /bin/bash -c` 换成 `OPEN_APP=0 exec /bin/bash -c`。若仅提示 Apple 无法验证应用，确认来源可信后，可在「系统设置 → 隐私与安全性」中选择「仍要打开」。

墨问不会自动迁移旧版 Qingzhou 桌面端的对话和登录凭据。

### 从源码构建

在运行 macOS 14 或更高版本的 Mac 上准备好 Xcode（推荐 26）、Git 和包含 Cargo 的稳定版 Rust。首次构建需要联网下载依赖。

```bash
git clone https://github.com/Yunz93/Mowen.git
cd Mowen
bash scripts/build-macos.sh
open dist/Mowen.app
```

1. **连接模型。** 在 Pi 模型目录选择服务商，按提示登录或使用自己的 API 密钥。选用 OpenAI 或 OpenAI Codex 的浏览器登录时，墨问会打开授权页。也可点击登录链接，按提示粘贴本次完整回调地址。已有凭据时会自动加载模型。首次输入 API 密钥后，点「加载模型」再从列表中选择。自定义 HTTPS 服务需支持 Chat Completions 和对应的模型列表接口。验证会发送一条简短请求，可能产生费用。
2. **新建项目。** 选择本地文件夹。初次体验可以先不勾选信任。点击项目旁的「＋」即可在同一目录新建对话。
3. **从只读任务开始。** 将工具模式切到「只读」，输入「找到这个项目的测试入口，告诉我如何只运行其中一个测试」，按 **⌘ Return** 发送。按 **⇧⌘I** 打开侧栏，检查 Pi 提到的文件。

## 主要功能

| 功能 | 使用方式 |
| --- | --- |
| 对话 | 搜索历史，从任意回复创建分支，在生成过程中补充要求或排队发送。支持图片、文本、PDF 和 Word 附件。 |
| 模型配置 | 在同一面板切换模型、思考强度和 Fast。可用选项取决于模型和服务商，Fast 可能增加费用。 |
| 项目侧栏 | 输入 `@` 引用文件。分屏对比已暂存和未暂存的改动，选中行号添加评论并发给 Pi。运行 zsh 终端或预览本地服务。 |
| 资源 | 管理技能、插件、提示词模板和 MCP 服务器。项目约定可先查看，再按需加入消息。 |
| 迷你窗口 | 按 **⇧⌘M** 切换到可置顶的小窗。切回标准窗口后，草稿和正在生成的回复都保留。 |

按 **⌘N** 新建对话，**⌘K** 搜索，**⌘,** 打开设置。更多用法见[使用指南](docs/USAGE.zh-CN.md)。

## 切换语言

首次启动时可以直接选择语言。之后按 **⌘,** 打开「设置 → 语言」，选择 **简体中文** 或 **English**。默认「跟随系统」，macOS 首选语言为中文时显示简体中文，其他语言显示英文。

切换立即生效，重启后保留。Pi 从下一轮起默认使用所选语言回复，你也可以在消息里指定其他语言。已有消息、草稿和文件内容保持原样。

## 文件夹信任、审批与数据

新项目默认不信任文件夹。主动开启后，同一项目下的所有对话均可自动读取、检索、编辑和写入目录内的普通文件，仍受工具模式限制。可在项目菜单随时撤销信任。

| 审批策略 | 行为 |
| --- | --- |
| 请求批准 | 独立对话默认使用。除已信任的文件操作外，工具调用逐次询问。 |
| 替我批准 | 新项目默认使用。项目内常规检索、构建和测试直接在 macOS 沙箱中运行。其他符合条件的操作由当前模型独立审核，可能额外计费。删除、越界、外发、提权和无法判断的操作需你确认。 |
| 按风险询问 | 在已信任的操作之外，允许 Pi 内置的读取工具自动读取会话目录内符合条件的普通文件。 |
| 禁用工具 | 拦截模型的工具调用，包括已信任的操作。已启用的插件仍可加载。 |

**审批针对模型发起的工具调用。** 插件、本地 MCP 服务器和终端命令可使用当前账户的权限。仅安装可信代码。提交前应核对完整的改动清单，包括未跟踪文件。

API 密钥保存在 macOS 钥匙串。Pi 在应用专用的 Agent 目录管理 OAuth 凭据。墨问将对话、附件和工具结果保存在 `~/Library/Application Support/MowenChat/`，应用层不额外加密。请求可能把历史消息、附件和工具输出发给当前服务商。切换服务商或分享日志前，请检查相关内容。

## 参与贡献

源码结构、测试方法和双架构构建见[开发指南](docs/README.md)。反馈问题时，请附上 macOS 版本、芯片架构、复现步骤和脱敏后的示例。

墨问采用 [MIT 许可证](LICENSE)。[Pi](Sources/ChatCore/Pi/PI-LICENSE)、[xterm.js](Sources/Mowen/TerminalKit/LICENSE-xterm) 及其[尺寸适配插件](Sources/Mowen/TerminalKit/LICENSE-addon-fit) 保留各自的许可证。
