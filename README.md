# Mowen · 墨问

**A native macOS client for [Pi](https://github.com/earendil-works/pi).** Work on a local project, review a diff, run tests and preview the result alongside your conversation.

[简体中文](README.zh-CN.md) · [Development](docs/README.md) · [Changelog](CHANGELOG.md) · [MIT license](LICENSE)

[![SwiftUI and Rust CI](https://github.com/Yunz93/Mowen/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Yunz93/Mowen/actions/workflows/ci.yml)
![macOS 14 and later](https://img.shields.io/badge/macOS-14%2B-252525)
![Apple silicon and Intel](https://img.shields.io/badge/Mac-Apple_silicon_%C2%B7_Intel-226e63)

<img src="docs/images/mowen-cover-en.webp" alt="Mowen, a native Mac client for Pi Agent built with SwiftUI and Rust, showing the chat window and model settings" width="100%">

Mowen uses SwiftUI for the interface and Rust for session management and local processes. The app bundles one pinned version of Pi and Node.js. You can keep your existing command-line setup. The interface is available in English and Simplified Chinese.

## Quick start

[Download the universal DMG](https://github.com/Yunz93/Mowen/releases/latest) · [Watch the demo](https://mowen.yunz93.dev/?lang=en) · [Download the video (1080p)](https://github.com/Yunz93/Mowen/releases/download/v1.0.1/Mowen-Pi-Agent-Mac-v1.0.1.mp4)

### Install v1.0.2 on macOS 14 or later

The app and disk image are signed with Developer ID but **have not been notarized by Apple**. If macOS reports malware or damage, or automatically moves Mowen to the Trash, stop and [check the warning](https://support.apple.com/en-us/102445).

Review the [installer](scripts/install-macos.sh) before running it in Terminal. It verifies the checksum and signatures, removes the download quarantine flag only from the verified DMG copy and app, then installs Mowen in `~/Applications` and opens it. No sudo is needed. Existing copies are left untouched.

```bash
(for h in mowen blog; do s=$(curl -qfsLm20 https://$h.yunz93.dev/mw) && exec /bin/bash -c "$s"; done)
```

If the website returns HTTP 403 or times out, the command tries a second address that redirects to the [versioned script on GitHub](https://raw.githubusercontent.com/Yunz93/Mowen/v1.0.2/scripts/install-macos.sh). To skip launch, replace `exec /bin/bash -c` with `OPEN_APP=0 exec /bin/bash -c`. If macOS only warns that it cannot verify Mowen, confirm the source before selecting **System Settings → Privacy & Security → Open Anyway**.

Mowen does not automatically migrate conversations or credentials from the earlier Qingzhou desktop client.

### Build from source

On a Mac running macOS 14 or later, install Xcode (26 recommended), Git and stable Rust with Cargo. The first build downloads dependencies.

```bash
git clone https://github.com/Yunz93/Mowen.git
cd Mowen
bash scripts/build-macos.sh
open dist/Mowen.app
```

1. **Connect a model.** Choose a provider from the Pi catalog and use its supported sign-in method or your own API key. OpenAI and OpenAI Codex browser sign-in opens the authorization page automatically. You can also open the link and paste the full callback URL when prompted. Saved credentials load the model list automatically. For a new API key, click **Load models** and choose a model. Custom HTTPS services must support Chat Completions and a matching models endpoint. Verification sends a short request that may incur a charge.
2. **Open a project.** Choose **New project** and select a local folder. Leave folder trust off while you explore. Use the **+** beside the project to start another conversation in the same folder.
3. **Try a read-only task.** Select **Read only** in the tool menu and ask Pi to find the test entry point and explain how to run one test. Press **⌘ Return** to send. Use **⇧⌘I** to inspect the files it mentions.

## Language

Choose **English** or **简体中文** on first launch or in **Settings → Language** (⌘,). The default, **System**, uses Simplified Chinese when your preferred macOS language is Chinese and English otherwise.

The interface switches immediately and remembers your choice. Pi uses the selected language for new replies unless you ask for another language. Existing messages, drafts and files stay as they are.

## Working with Pi

| In Mowen | What you can do |
| --- | --- |
| Conversations | Search history, branch from a reply, queue a follow-up or add guidance while Pi works. Attach images, text, PDFs and Word documents. |
| Model controls | Choose the model, thinking level and Fast mode in one panel. Available options depend on the provider and model. Fast may cost more. |
| Project sidebar | Reference files with `@`, review staged and unstaged changes side by side, and send line comments back to Pi. Run zsh sessions or preview a local server. |
| Resources | Manage skills, extensions, prompt templates and MCP servers. Inspect project instructions before adding them to a message. |
| Mini window | Press **⇧⌘M** to keep a compact window above other apps. Switch back without losing your draft or interrupting the response. |

Use **⌘N** for a new conversation, **⌘K** to search and **⌘,** for settings.

## Trust, approvals and local data

Folder trust is opt-in. It lets Pi read, search, edit and write ordinary files within that folder across the project's conversations, subject to the selected tool mode. You can revoke trust from the project menu.

| Approval policy | Behavior |
| --- | --- |
| Ask me · 请求批准 | The default for standalone chats. Asks before tool calls except for trusted file operations. |
| AI review · 替我批准 | The default for new projects. Routine project searches, builds and tests run in a macOS sandbox. The model reviews other eligible actions separately and may incur charges. Deletions, access outside the project, external transfers, privilege changes and uncertain actions require confirmation. |
| Ask by risk · 按风险询问 | Also allows eligible in-folder reads by Pi's built-in read tool. |
| Disable tools · 禁用工具 | Blocks model tool calls, including trusted operations. Enabled extensions can still load. |

**Approvals apply to model tool calls.** Extensions, local MCP servers and terminal commands can run with your account's permissions. Only install code you trust. Check the full change list before committing, including untracked files.

API keys are stored in macOS Keychain. Pi manages OAuth credentials in the app's agent directory. Mowen stores chats, attachments and tool results in local files under `~/Library/Application Support/MowenChat/` without app-level encryption. Requests can send conversation history, attachments and tool output to the selected provider. Review that context before switching providers or sharing logs.

## Contributing

See the [development guide](docs/README.md) for the source layout, tests and universal builds. For a bug report, include your macOS version, chip, steps to reproduce and a redacted example.

Mowen is distributed under the [MIT license](LICENSE). [Pi](Sources/ChatCore/Pi/PI-LICENSE), [xterm.js](Sources/Mowen/TerminalKit/LICENSE-xterm) and its [fit addon](Sources/Mowen/TerminalKit/LICENSE-addon-fit) retain their own licenses.
