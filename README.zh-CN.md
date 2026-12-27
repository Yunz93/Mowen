# 墨问 · Pi Agent Mac 原生客户端

[English](README.md) · [官网](https://mowen.yunz93.dev/?lang=zh) · [下载 macOS 版](https://github.com/Yunz93/Mowen/releases/latest) · [使用指南](docs/USAGE.zh-CN.md) · [开发指南](docs/README.md) · [更新记录](CHANGELOG.md) · [MPL-2.0](LICENSE)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/mowen-main-dark-zh.webp">
  <img src="docs/images/mowen-main-zh.webp" alt="墨问主窗口，左侧是项目对话，中间是补货清单，右侧预览库存计算源码" width="100%">
</picture>

[观看 45 秒宣传片](https://mowen.yunz93.dev/?lang=zh#film) · [下载原片（1080p）](https://mowen.yunz93.dev/downloads/Mowen-Pi-Agent-Mac.mp4) · [体验任务引导与排队](https://mowen.yunz93.dev/?lang=zh#parallel)

**自由选择模型，并行推进任务。** 墨问把 [Pi Agent](https://github.com/earendil-works/pi) 带到 Mac，支持本机 Agent Skills、MCP 和智能审批。应用内置 Pi 和 Node.js，无需改动现有命令行环境。

[![SwiftUI 和 Rust 持续集成](https://github.com/Yunz93/Mowen/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Yunz93/Mowen/actions/workflows/ci.yml)
![macOS 14 及以上](https://img.shields.io/badge/macOS-14%2B-252525)
![Apple 芯片和 Intel](https://img.shields.io/badge/Mac-Apple_silicon_%C2%B7_Intel-226e63)

## 墨问能做什么

| 功能 | 使用方式 |
| --- | --- |
| **[自由选择模型](https://mowen.yunz93.dev/?lang=zh#models)** | 连接 OpenAI、Anthropic、Google、DeepSeek 等服务商或自定义兼容服务。直接切换已验证的模型，按模型能力调整思考强度和 Fast 模式。 |
| **[并行推进任务](https://mowen.yunz93.dev/?lang=zh#parallel)** | 让 Pi 编辑文件、执行命令、运行测试。为不同对话创建独立 Git 工作树，也可以启动只读子任务排查问题。 |
| **[接入已有工具](https://mowen.yunz93.dev/?lang=zh#extensions)** | 输入 `@` 引用本机 Agent Skills，输入 `/` 调用模板。按需安装 Pi 扩展，连接本机或远程 MCP 服务。 |
| **[智能审批](https://mowen.yunz93.dev/?lang=zh#approval)** | 自己决定信任哪些文件夹。使用「替我批准」时，模型独立审核符合条件的操作。删除、越界和外发仍需你确认。 |
| **[Mac 原生窗口](https://mowen.yunz93.dev/?lang=zh#native)** | 单击 Mac 菜单栏的墨问图标打开 Mini，按 **⇧⌘M** 切换窗口。主窗口与 Mini 共用对话，切换时保留草稿、选区和正在生成的回复。 |

### 从主窗口切到 Mini

按 **⇧⌘M**，在编辑器旁继续同一段对话。在主窗口点模型名称，可以切换已验证的模型、调整思考强度，或在支持的模型上开启 Fast 模式。

<p align="center">
  <img src="docs/images/mowen-mini-zh.webp" alt="在 Mini 中继续查看同一份补货清单" width="31%">
  &nbsp;&nbsp;
  <img src="docs/images/mowen-configuration-zh.webp" alt="模型、思考强度与 Fast 模式设置" width="56%">
</p>

### 任务执行到一半，想补一句

比如，Pi 正在修复登录问题，你想起还有一个要求。

- **引导本轮** · 按 **⌥⌘回车** 发送「保留原有接口」，让 Pi 在当前任务里考虑这条要求。
- **排队发送** · 按 **⌘回车** 把「再跑一遍完整测试」排到本轮结束后。
- **并行开发** · 另开一段独立工作树对话，同时处理另一项修改。普通对话分支仍会共用当前目录。

需要回看或恢复文件时，请在**任务开始前**开启检查点。之后可以按轮对比已保存的版本，逐个文件确认恢复。

## 在 macOS 14 及以上版本安装 v1.3.3

应用和磁盘映像均已使用 Developer ID 签名，**未经 Apple 公证**。如果系统报告恶意软件、应用已损坏，或自动将墨问移入废纸篓，请停止安装并[核对 Apple 的提示说明](https://support.apple.com/zh-cn/102445)。

请先查看[启动脚本](install.sh)和[安装脚本](scripts/install-macos.sh)，再在「终端」中执行以下命令。脚本会校验安装包和签名，仅清除已验证副本的隔离标记，原位更新墨问，保留对话和设置。首次安装默认使用 `/Applications`，没有写入权限时使用 `~/Applications`，无需 sudo。如果墨问正在运行，重启应用即可使用新版。

```bash
curl -fsSL https://raw.githubusercontent.com/Yunz93/Mowen/main/install.sh | bash
```

若官网返回 403 或超时，启动脚本会改从 GitHub 获取安装脚本，校验 SHA-256 后再运行。安装后暂不启动时，将 `| bash` 换成 `| OPEN_APP=0 bash`。若仅提示 Apple 无法验证应用，确认来源可信后，可在「系统设置 → 隐私与安全性」中选择「仍要打开」。

墨问不会自动迁移旧版 Qingzhou 桌面端的对话和登录凭据。

### 连接模型，开始第一个项目

1. **连接模型。** 选择服务商，再按提示使用 OAuth 登录或填写 API 密钥。选择 OpenAI 或 OpenAI Codex 的浏览器登录后，墨问会自动打开授权页。登录后从列表中选择模型，点击「验证并使用」。首次输入 API 密钥后点「加载模型」。自定义 HTTPS 服务需支持 Chat Completions 和对应的模型列表接口。验证会发送一条简短请求，可能产生费用。旧版保存的模型没有与凭据绑定的验证记录，首次使用需重新验证。
2. **新建项目。** 选择本地文件夹。初次体验可以先不勾选信任。点击项目旁的「＋」即可在同一目录新建对话。
3. **从只读任务开始。** 将工具模式切到「只读」，输入「找到这个项目的测试入口，告诉我如何只运行其中一个测试」，按 **⌘ Return** 发送。按 **⇧⌘I** 打开侧栏，检查 Pi 提到的文件。

## 工作区速查

<details>
<summary>窗口、文件、提示词和快捷键</summary>

| 功能 | 使用方式 |
| --- | --- |
| 对话 | 搜索历史，从任意回复创建分支。生成中按 ⌘↩ 排队，按 ⌥⌘↩ 引导本轮，也可在右侧队列中将文字消息转为引导。支持图片、文本、PDF 和 Word 附件。 |
| Markdown | 标准和迷你窗口都能显示你和 Pi 消息里的列表、引用、表格与代码。可以单独复制代码块，也可以复制整条消息的 Markdown 原文。 |
| 模型配置 | 选择服务商，点模型名称即可切换到当前凭据下已验证的模型。按模型支持情况调整思考强度和 Fast，Fast 可能增加费用。 |
| 提示词模板 | 在 **资源 → 模板** 新建项目或全局模板。两种窗口都能用 `/` 搜索名称，或通过 **＋ → 提示词模板** 选择。项目内置构建、测试和启动模板，选择后只填入草稿。 |
| 草稿与文件 | 用标签切换多个文件。未发消息和未保存的编辑会在本机保留。退出时可以保留草稿、全部保存或取消退出。 |
| 项目侧栏 | 预览 Markdown、代码、表格和文档。编辑 UTF-8 文件，按 **⌘S** 保存。输入 `@` 引用文件。分屏对比已暂存和未暂存的改动，选中行号添加评论并发给 Pi。运行 zsh 终端或预览本地服务。 |
| 资源 | 查找本机 Agent Skills，用 `@` 引用到草稿。单独管理 Pi 插件，浏览 MCP 服务及项目约定。 |
| 迷你窗口 | 墨问运行时，即使关闭、隐藏或最小化窗口，也能单击菜单栏图标唤回 Mini。按 **⇧⌘M** 回到标准窗口。 |

按 **⌘N** 新建对话，**⌘K** 搜索，**⌘,** 打开设置。更多用法见[使用指南](docs/USAGE.zh-CN.md)。

### 切换语言

首次启动时可以直接选择语言。之后按 **⌘,** 打开「设置 → 语言」，选择 **简体中文** 或 **English**。默认「跟随系统」，macOS 首选语言为中文时显示简体中文，其他语言显示英文。

切换立即生效，重启后保留。Pi 从下一轮起默认使用所选语言回复，你也可以在消息里指定其他语言。已有消息、草稿和文件内容保持原样。

</details>

<details>
<summary>独立工作树、对话分支和检查点限制</summary>

- 在项目菜单选择 **新建独立工作树对话…**，从主仓库 HEAD 创建新分支和独立目录。未提交的修改留在原目录。工作树沿用项目信任，检查点单独开启。删除对话会保留工作树和分支。
- 在 **… → 对话分支** 查看分叉位置、切换对话，或从某轮回复继续。对话分支共用当前目录，切换时不会回退文件。
- 在 **Git** 面板点 **＋** 或 **－** 暂存或取消暂存文件。展开修改过的文本文件可逐块操作。提交只包含暂存区的改动，包括此前通过其他工具暂存的内容。

### 可选的任务检查点

检查点**默认关闭**。在任务开始前打开「… → 任务检查点」，按工作目录开启。用「… → 按轮查看变更」对比已保存的版本。墨问在本机保存变动前后的 UTF-8 文本，每份上限 512 KiB，每轮合计上限 8 MiB，优先保留恢复所需的原文。恢复前逐个文件查看并确认。本轮新建的文件会移到废纸篓。文件后来又有修改时会停止恢复。

变化清单比较任务前后的项目目录，可能包含同期手动编辑。扫描会跳过隐藏路径、常见依赖、链接和已识别的敏感文件名，最多检查 5,000 项。扫描不完整时禁用恢复。关闭开关后停止保存新副本，已有记录可在「… → 任务检查点」中清除。移除项目时也会清理项目的变化记录、检查点和项目模板。

</details>

## 文件夹信任、审批与数据

新项目默认不信任文件夹。主动开启后，同一项目下的所有对话均可自动读取、检索、编辑和写入目录内的普通文件，仍受工具模式限制。可在项目菜单随时撤销信任。

| 审批策略 | 行为 |
| --- | --- |
| 请求批准 | 独立新对话默认使用。已信任的普通文件操作、只读沙箱查询和沙箱内的常规项目构建、测试可直接执行。其他操作由你审核。 |
| 替我批准 | 新项目默认使用。信任文件夹后，项目内常见的 Python 和 Node 内联查询也可直接在只读沙箱中运行。其他符合条件的操作由当前模型独立审核，可能额外计费。删除、越界、联网、外发、提权和无法判断的操作需你确认。 |
| 完全访问 | 二次确认后，当前对话的模型工具调用跳过审批，命令不再受墨问沙箱限制。可以读写项目外文件、删除数据和联网，风险较高。 |
| 自定义 | 选择「每次询问」「按风险询问」或「禁用工具」。旧版逐次审批保留为「每次询问」。 |

完全访问仅对本次运行中的指定对话有效。再次点击可恢复原策略。重启、切换模型或工具模式、更换工作目录、撤销信任或移除项目会清除授权。新对话、分支和子任务不继承。纯聊天、只读和子任务不能开启完全访问。

**审批针对模型发起的工具调用。** 插件、本地 MCP 服务器和终端命令可使用当前账户的权限。仅安装可信代码。提交前应核对完整的改动清单，包括未跟踪文件。

API 密钥保存在 macOS 钥匙串。Pi 在应用专用的 Agent 目录管理 OAuth 凭据。墨问将对话、附件和工具结果保存在 `~/Library/Application Support/MowenChat/`，应用层不额外加密。请求可能把历史消息、附件和工具输出发给当前服务商。切换服务商或分享日志前，请检查相关内容。

历史记录保存到 `chats.sqlite`，草稿保存在 `drafts.plist`。首次迁移后保留原 `chats.json` 作为备份。文件变化记录和已开启的检查点位于 `Changes/`。这些文件可能包含私有内容，请妥善保管。

## 技术架构

| 组件 | 职责 |
| --- | --- |
| [SwiftUI 与 AppKit](Sources/Mowen) | 流式显示回复，让主窗口和 Mini 共用对话状态。 |
| [Rust](backend/src) | 在本机保存会话、管理进程和检查工具请求。Swift 通过 [C 接口](Sources/CMowen/mowen.h) 调用 Rust。 |
| [内置 Pi](backend/src/pi-agent.mjs) | 使用随应用提供的 Node.js 运行 Agent 和工具，通过 JSON Lines 与 Rust 通信，向所选服务商发送模型请求。 |

无需全局安装 Pi 和 Node.js。在「设置 → 软件更新」中可以分别检查应用和墨问签名的兼容 Pi 引擎包，重启生效，不改动现有命令行环境。

### 从本地 Pi 导入

墨问自动检测 `~/.pi/agent` 或应用能读取到的 `PI_CODING_AGENT_DIR`。首次连接时可选择导入，也可以打开「Pi 引擎与扩展 → 引擎 → 从本地 Pi 同步」，手动选择其他 agent 目录。墨问记住上次选择，按需单向同步，保留原有 CLI 环境。

- 支持模型偏好、兼容 Chat Completions 的 HTTPS 接口、直接保存的 API 密钥与受支持的 OAuth 授权。请在「连接模型」中验证后使用。两端刷新 OAuth 令牌后可能需重新登录。
- 可复制技能、提示模板、本地扩展和已安装的资源包。新导入或更新的插件默认停用。MCP 服务可能执行本机命令或联网，同步前请核对配置。
- 从历史会话当前分支导入已完成的文字问答，作为独立对话继续。同步只追加同一分支的新问答，保留墨问内的修改和分叉，不继承原目录权限。

### 从源码构建

在运行 macOS 14 或更高版本的 Mac 上准备好 Xcode（推荐 26）、Git 和包含 Cargo 的稳定版 Rust。首次构建需要联网下载依赖。

```bash
git clone https://github.com/Yunz93/Mowen.git
cd Mowen
bash scripts/build-macos.sh
open dist/Mowen.app
```

## 参与贡献

源码结构、测试方法和双架构构建见[开发指南](docs/README.md)。反馈问题时，请附上 macOS 版本、芯片架构、复现步骤和脱敏后的示例。

## 许可证与品牌

墨问自有的全部代码、测试、脚本、配置、文档和美术资源统一采用 [Mozilla 公共许可证 2.0](LICENSE)，允许商用和二次开发。对外分发修改版时，请告知接收者如何获取受 MPL 约束的文件源码，包括你对这些文件的修改，并按 MPL-2.0 提供这些源码。不包含 MPL 代码的独立文件可以采用其他许可证。

[v1.2.1](https://github.com/Yunz93/Mowen/blob/v1.2.1/LICENSE) 及更早版本仍适用 MIT 许可证。原始声明见 [NOTICE](NOTICE)。[Pi](Sources/ChatCore/Pi/PI-LICENSE)、[xterm.js](Sources/Mowen/TerminalKit/LICENSE-xterm)、[尺寸适配插件](Sources/Mowen/TerminalKit/LICENSE-addon-fit)及其他依赖保留各自的许可证。

**墨问**、**Mowen**、项目标志和应用图标用于识别官方版本。公开分发修改版时，请使用独立品牌。欢迎注明「基于墨问开发」并链接到原项目。详见[品牌使用声明](BRANDING.md#中文)。
