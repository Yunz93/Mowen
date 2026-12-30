# Mowen · A native Mac client for Pi Agent

[简体中文](README.zh-CN.md) · [Website](https://mowen.yunz93.dev/?lang=en) · [Download for Mac](https://github.com/Yunz93/Mowen/releases/latest) · [Development](docs/README.md) · [Changelog](CHANGELOG.md) · [MPL-2.0](LICENSE)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/mowen-main-dark-en.webp">
  <img src="docs/images/mowen-main-en.webp" alt="Mowen on macOS with project chats, a restock report and the inventory code side by side" width="100%">
</picture>

[Watch the 45-second film](https://mowen.yunz93.dev/?lang=en#film) · [Download the film (1080p)](https://mowen.yunz93.dev/downloads/Mowen-Pi-Agent-Mac.mp4) · [Try steering and queueing](https://mowen.yunz93.dev/?lang=en#parallel)

**Choose your models. Run tasks in parallel.** Mowen brings [Pi Agent](https://github.com/earendil-works/pi) to macOS with local Agent Skills, MCP and AI-assisted approvals. Pi and Node.js are bundled, so you can keep your existing command-line setup.

[![SwiftUI and Rust CI](https://github.com/Yunz93/Mowen/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Yunz93/Mowen/actions/workflows/ci.yml)
![macOS 14 and later](https://img.shields.io/badge/macOS-14%2B-252525)
![Apple silicon and Intel](https://img.shields.io/badge/Mac-Apple_silicon_%C2%B7_Intel-226e63)

## Working with Pi

| Feature | What you can do |
| --- | --- |
| **[Models](https://mowen.yunz93.dev/?lang=en#models)** | Connect OpenAI, Gemini, Claude, Kimi, DeepSeek, GLM or MiniMax. Switch verified models and adjust thinking effort or Fast mode where available. |
| **[Parallel tasks](https://mowen.yunz93.dev/?lang=en#parallel)** | Ask Pi to edit files, run commands and test changes. Give separate chats their own Git worktrees, or launch a read-only subtask to investigate a question. |
| **[Skills and tools](https://mowen.yunz93.dev/?lang=en#extensions)** | Type `@` to attach a local Agent Skill or `/` to reuse a prompt. Add Pi extensions and connect local or remote MCP servers. |
| **[Approvals](https://mowen.yunz93.dev/?lang=en#approval)** | Decide which folders to trust. With **Approve for me**, the model reviews eligible actions. Deletion, outside access and external transfers still need your approval. |
| **[Native Mac windows](https://mowen.yunz93.dev/?lang=en#native)** | Click Mowen in the Mac menu bar to open Mini, or press **⇧⌘M** to switch windows. Your draft, selection and streaming reply follow you between windows. |

### From the main window to Mini

Press **⇧⌘M** to keep the same chat beside your editor. Click the avatar in the composer to choose a bot. Open the model controls in the picker to switch models, adjust thinking effort or turn on Fast mode when available.

<p align="center">
  <img src="docs/images/mowen-mini-en.webp" alt="Mini showing the same restock report" width="31%">
  &nbsp;&nbsp;
  <img src="docs/images/mowen-configuration-en.webp" alt="Model, thinking level and Fast mode controls" width="56%">
</p>

### While a task is running

You ask Pi to fix a sign-in issue. Halfway through, you remember that the public API must stay the same.

- **Steer this turn** with **⌥⌘Return** to add “Keep the public API unchanged.”
- **Queue a follow-up** with **⌘Return** to ask for a full test run afterward.
- **Work in parallel** by starting a chat in a separate worktree for an unrelated change. A conversation branch alone shares the current folder.

Turn on checkpoints **before** a task if you want to compare saved versions by turn. Review and confirm each file before restoring it.

## Install v1.4.1 on macOS 14 or later

Bots and group projects require 2.0. Back up your data and get the universal DMG from the [2.0 beta releases](https://github.com/Yunz93/Mowen/releases). To get subsequent betas, enable **Receive Beta updates** in **Settings → Software Updates**. It is off by default. Turning it off never downgrades the app.

**[Download the universal DMG](https://github.com/Yunz93/Mowen/releases/download/v1.4.1/Mowen-1.4.1-universal.dmg)** · [SHA-256](https://github.com/Yunz93/Mowen/releases/download/v1.4.1/Mowen-1.4.1-universal.dmg.sha256) · Apple silicon and Intel

The app and DMG are signed with Developer ID and notarized by Apple. Open the DMG, drag Mowen to Applications, then launch it from there. No Terminal command is needed.

Already using Mowen? Go to **Settings → Software Updates** to install 1.4.1.

<details>
<summary>Install or update from Terminal (optional)</summary>

Review the [bootstrap](install.sh) and [installer](scripts/install-macos.sh) first. The installer downloads the latest stable release, checks its SHA-256 checksum and signatures, and installs it in place. Your chats and settings are preserved.

```bash
curl -fsSL https://raw.githubusercontent.com/Yunz93/Mowen/main/install.sh | bash
```

If the website times out or returns HTTP 403, the script fetches the installer from GitHub. Replace `| bash` with `| OPEN_APP=0 bash` to skip automatic launch.

</details>

Mowen does not automatically migrate conversations or credentials from the earlier Qingzhou desktop client.

### Connect a model and start a project

1. **Connect a model.** Choose a provider in **Connect a model**, then sign in with OAuth or enter an API key. OpenAI and OpenAI Codex browser sign-in opens the authorization page automatically. Follow the prompts to return to Mowen. After sign-in, choose a model from the list and click **Verify & use**. For a new API key, click **Load models**. Verification sends a short request that may incur a charge. Models saved before credential-specific verification was introduced need to be verified again.
2. **Choose a working folder.** Select a folder in the chat header or when creating a group. Mowen creates a project for the folder or reuses the existing one. Leave the folder blank for an independent chat. Use **+** beside a project to start another chat there.
3. **Try a read-only task.** Select **Read only** in the tool menu and ask Pi to find the test entry point and explain how to run one test. Press **⌘ Return** to send. Use **⇧⌘I** to inspect the files it mentions.

### Connections, usage and extensions

The first-run guide offers local Pi import, a recommended provider and API key setup. You can skip setup or go back before verification. For an existing DeepSeek connection, leave the key field blank to reuse the saved key for that endpoint. For OAuth, choose **Sign in again** to refresh your login without signing out first. Switch to a supported model to continue a chat from a different provider or a custom endpoint.

Press **⇧⌘J** or choose **Task usage** in the sidebar to see usage across all chats. Choose **Task usage** from a chat’s **More** menu to see that chat’s usage. Use the selector in the title bar to switch between all chats, the current chat, and a specific project. Usage is grouped by provider and model in MToken (1 million tokens). [Published API rates](backend/src/pricing.mjs) provide a per-response estimate, including an API equivalent for subscriptions. USD and CNY totals are separate. Unpriced replies count toward usage only. Legacy estimates stay separate. Imported history, independent AI reviews and deleted chats are excluded.

Under **Pi engine and extensions**, choose **Disabled**, **Selected projects** or **All chats** for each plugin and MCP server. Existing entries retain their previous state. New or updated executable extensions start disabled. Scope changes apply on the next turn and control loading only. Tool approvals still apply.

## Workspace reference

<details>
<summary>Windows, files, prompts and shortcuts</summary>

| In Mowen | What you can do |
| --- | --- |
| Conversations | Search history and branch from a reply. While Pi works, queue a follow-up with ⌘↩ or steer the current turn with ⌥⌘↩. You can also steer with a queued text message on the right. Attach images, text, PDFs and Word documents. |
| Markdown | Both windows render your messages and Pi’s replies, including lists, quotes, tables and code. Copy a code block on its own or copy the original Markdown for the entire message. |
| Model controls | Open the model controls in the bot picker to switch verified models for this chat. The saved bot keeps its default model. Adjust the thinking level and Fast mode where supported. Fast may cost more. |
| Prompt templates | Create a template for one project or all chats under **Resources → Prompts**. Type `/` to find it by name, or use **+ → Prompt templates** in either window. Project templates include build, test and start prompts. Inserting a template only updates the draft. |
| Drafts and files | Open several files in tabs. Unsent messages and unsaved edits are saved locally. When you quit, keep the drafts, save all edits or cancel. |
| Project sidebar | Preview Markdown, code, tables and documents. Edit UTF-8 files and save with **⌘S**. Reference files with `@`, review staged and unstaged changes side by side, and send line comments back to Pi. Run zsh sessions or preview a local server. |
| Resources | Find installed Agent Skills and add one to a draft with `@`. Manage Pi plugins separately, browse MCP servers, and review project instructions. |
| Mini window | While Mowen is running, click its menu bar icon to bring back Mini even after closing, hiding or minimizing the window. Press **⇧⌘M** to return to the full window. |

Use **⌘N** for a new conversation, **⌘K** to search and **⌘,** for settings.

### Language

Choose **English** or **简体中文** on first launch or in **Settings → Language** (⌘,). The default, **System**, uses Simplified Chinese when your preferred macOS language is Chinese and English otherwise.

The interface switches immediately and remembers your choice. Pi uses the selected language for new replies unless you ask for another language. Existing messages, drafts and files stay as they are.

</details>

<details>
<summary>Git worktrees, conversation branches and checkpoint limits</summary>

- Use **New chat in a worktree…** in the project menu to start from the primary repository’s HEAD. Each checkout gets its own branch and files. Uncommitted changes stay in the original folder. Worktrees inherit project trust and keep their own checkpoint preference. Deleting the chat leaves the checkout and branch intact.
- Open **… → Conversation branches** to switch between related chats or fork at a completed turn. Forks share the current directory. Switching chats leaves files on disk unchanged.
- In **Git**, use **+** or **−** to stage or unstage a file. Expand a modified text file to stage individual hunks. A commit includes only the staged changes, including any changes previously staged outside Mowen.

### Optional checkpoints

Checkpoints are **off by default**. Enable them in **… → Task checkpoints** before starting a task. Use **… → Changes by turn** to inspect saved versions. Mowen stores UTF-8 text before and after edits, up to 512 KiB per copy and 8 MiB total per turn, prioritizing originals for restore. Review each file and confirm its restore separately. Restoring a newly created file moves it to the Trash. Later edits block a restore.

The change list compares the project before and after a turn, so it can include manual edits. It skips hidden paths, common dependencies, links and known sensitive filenames. Scans stop at 5,000 entries. Incomplete scans disable restore. Turning checkpoints off stops new copies. Clear previous records in **… → Task checkpoints**. Removing a project permanently deletes its chats, attachments, drafts, reports, checkpoints and project templates. Local files, Git worktrees and independent chats are preserved.

</details>

## Trust, approvals and local data

Folder trust is opt-in. It lets Pi read, search, edit and write ordinary files within that folder across the project's conversations, subject to the selected tool mode. You can revoke trust from the project menu.

| Approval policy | Behavior |
| --- | --- |
| Ask for approval · 请求批准 | Default for new standalone chats. Trusted file operations, sandboxed queries and routine sandboxed project builds and tests run directly. You review other actions. |
| Approve for me · 替我批准 | Default for chats started from a project row. In trusted projects, common inline Python and Node queries also run directly in a read-only sandbox. The selected model independently reviews eligible requests, which may cost extra. You approve deletions, access outside the workspace, other network use, transfers, privilege changes and uncertain actions. |
| Full access · 完全访问 | Requires a second confirmation. Turns off tool approvals and the command sandbox for this chat. The agent can change files outside the project, delete data and use the network. High risk. |
| Custom · 自定义 | Choose Ask every time, Ask by risk or Disable tools. Existing per-call approval settings remain under Ask every time. |

**Approve for me** and **Ask by risk** allow public web research automatically. **Ask for approval** asks once per turn, including when you decline. Bing receives search terms and the current model receives page text. Avoid private search terms. Uploads, authenticated commands and private network access still require separate approval.

Full access lasts only for this chat in the current app session. Select it again to restore the previous policy. Restarting Mowen, switching models, tool modes or folders, revoking trust or removing the project clears the grant. New chats, branches and subtasks never inherit it. Chat-only mode, read-only mode and subtasks cannot enable it.

**Approvals apply to model tool calls.** Extensions, local MCP servers and terminal commands can run with your account's permissions. Only install code you trust. Check the full change list before committing, including untracked files.

API keys use macOS Keychain by default. You can also encrypt them locally with a separate master password or keep them in memory until you quit Mowen. Pi manages OAuth credentials in the app's agent directory. Mowen stores chats, attachments and tool results in local files under `~/Library/Application Support/MowenChat/` without app-level encryption. Requests can send conversation history, attachments and tool output to the selected provider. Review that context before switching providers or sharing logs.

Chat history is stored in `chats.sqlite` and drafts in `drafts.plist`. The first migration keeps the original `chats.json` as a backup. File change reports and any enabled checkpoints live under `Changes/`. These files can contain private data. Protect backups accordingly.

## Inside Mowen

| Layer | What it does |
| --- | --- |
| [SwiftUI and AppKit](Sources/Mowen) | Render streaming replies and keep the main and Mini windows in sync. |
| [Rust](backend/src) | Persist sessions locally, manage processes and check tool requests. Swift calls Rust through a [C interface](Sources/CMowen/mowen.h). |
| [Embedded Pi](backend/src/pi-agent.mjs) | Run the agent and tools on the bundled Node.js runtime. Pi exchanges JSON Lines with Rust and contacts the provider you select. |

No global Pi or Node.js install is required. **Settings → Software Updates** checks for the app and signed, compatible Pi engine packages separately. Restart to apply updates. Your command-line setup stays intact.

### Import from a local Pi installation

Mowen detects `~/.pi/agent` or `PI_CODING_AGENT_DIR` when available. Choose what to copy during setup or open **Pi & extensions → Engine → Sync from local Pi**. You can select another agent directory. Sync runs on demand, remembers your selection and leaves the CLI installation intact.

- Import model preferences, literal API keys and supported OAuth credentials for the seven supported providers. Verify the model in **Connect a model**. Either client may need a fresh login after OAuth token rotation.
- Copy skills, prompt templates, local extensions and installed packages. New or updated plugins start disabled. Review MCP servers before syncing as they may run local commands or connect to the network.
- Continue the active branch of a session as a standalone chat. Only completed text exchanges are copied. Sync appends matching history and keeps divergent chats, local edits and folder permissions intact.

### Build from source

On a Mac running macOS 14 or later, install Xcode (26 recommended), Git and stable Rust with Cargo. The first build downloads dependencies.

```bash
git clone https://github.com/Yunz93/Mowen.git
cd Mowen
bash scripts/build-macos.sh
open dist/Mowen.app
```

For local performance checks, build the backend and run `MOWEN_SOAK_SECONDS=300 bash scripts/benchmark.sh`. The benchmark uses isolated simulated streams and SQLite, then measures history grouping and usage aggregation in Swift. It requires no model credentials.

## Contributing

See the [development guide](docs/README.md) for the source layout, tests and universal builds. For a bug report, include your macOS version, chip, steps to reproduce and a redacted example.

## License and branding

All first-party code, tests, scripts, configuration, documentation and artwork are covered by the [Mozilla Public License 2.0](LICENSE). You may use it commercially and build your own client. If you distribute a modified build, tell recipients how to obtain the source of the MPL-covered files, including your changes, under the same license. Separate files that contain no MPL-covered code may use a different license.

Versions through [v1.2.1](https://github.com/Yunz93/Mowen/blob/v1.2.1/LICENSE) remain available under MIT. See [NOTICE](NOTICE) for attribution. [Pi](Sources/ChatCore/Pi/PI-LICENSE), [xterm.js](Sources/Mowen/TerminalKit/LICENSE-xterm), its [fit addon](Sources/Mowen/TerminalKit/LICENSE-addon-fit) and other dependencies retain their own licenses.

**Mowen**, **墨问**, the logo and app icons identify official builds. Use distinct branding for modified distributions. You can credit Mowen and link to the original project. See the [brand policy](BRANDING.md) for examples.
