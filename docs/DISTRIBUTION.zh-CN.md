# 墨问 macOS 安装包

## 一键安装与升级

官网和 README 共用[启动脚本](../install.sh)。它先从官网下载[安装脚本](../scripts/install-macos.sh)，遇到 403、超时或校验失败时改用 GitHub main 中的副本。只有 SHA-256 匹配时才执行。

在线安装默认查询 GitHub 最新正式版。再次运行同一条命令会原位更新已签名的墨问。首次安装优先使用 `/Applications`，无写入权限时使用 `~/Applications`。两个位置都有副本时优先更新用户目录。更新后自动打开应用，已运行的实例不会被强制退出，请重启应用载入新版。

```bash
curl -fsSL https://raw.githubusercontent.com/Yunz93/Mowen/main/install.sh | bash
```

直接运行上方命令会自动安装最新正式版。使用 `--dmg` 或 `DMG_FILE` 指定本地镜像时，脚本从标准文件名 `Mowen-版本号-universal.dmg` 识别版本，并联网获取官方 SHA-256 校验文件。镜像改名后请显式传入 `RELEASE_TAG`，它优先于文件名。v1.0.2 以及未提供版本号且无法从文件名识别版本的旧包沿用 v1.0.2 的内置校验值。设置 `OPEN_APP=0` 可跳过启动。

```bash
bash scripts/install-macos.sh --dmg "$HOME/Downloads/Mowen-1.4.1-universal.dmg"
```

脚本检查 DMG 的 SHA-256、Developer ID、应用标识和版本，仅对验证后的副本移除下载隔离标记。新应用在目标目录内完成准备和验证后才替换旧版，不改动对话、设置或凭据。安装锁阻止并发操作。符号链接和其他同名应用不会被覆盖。换入失败时恢复旧版，若目标已被其他程序占用则保留备份并显示路径。出现恶意软件、损坏或自动移入废纸篓提示时请停止安装。

运行 `bash scripts/test-install-macos.sh` 测试下载切换、版本解析、并发和恢复。附加已签名 DMG 路径可在临时目录测试首次安装和同版覆盖。修改实际安装脚本时，须同步官网仓库的 `static/mowen/install.sh`，并用 `shasum -a 256 scripts/install-macos.sh` 更新根目录 `install.sh` 的摘要。上线后检查两份副本。

```bash
curl -fsSL https://mowen.yunz93.dev/install.sh | cmp - scripts/install-macos.sh
curl -fsSL https://raw.githubusercontent.com/Yunz93/Mowen/main/scripts/install-macos.sh | cmp - scripts/install-macos.sh
```

## 本机与内部验证

使用 macOS、Xcode 26、Rust stable。先安装两个编译目标。单架构开发构建可继续使用 `bash scripts/build-macos.sh`。

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
bash scripts/package-macos.sh --test
```

测试产物为 `dist/Mowen-test-universal.dmg`，仅使用临时签名，不能作为公证版发给普通用户。CI 在 macOS 26 生成这一包。CI 还会读取应用内置 Pi 目录并验证模型列表。可在 Mac 上单独运行 `MOWEN_PI_RUNTIME="$PWD/dist/Mowen.app/Contents/Resources/Pi" swift test --filter testEmbeddedCatalogAndPackages`。

所有模式均先创建只读镜像（UDRO），再用 LZMA 压缩成 ULMO，最后按模式签名。压缩只改变下载大小，应用和内置 Node.js 均保留 Apple 芯片和 Intel 两种架构。脚本检查镜像格式、完整性和挂载后的应用签名与架构。

## 已签名应用打包（不公证）

需要单独分发未公证版本时，先运行 `bash scripts/build-macos.sh --universal`，再用本机 AppleSigner 对应用及内置组件签名。将签名后的应用路径交给打包脚本。

```bash
export MOWEN_SIGN_IDENTITY="Developer ID Application: Your Team (TEAMID)"
bash scripts/package-macos.sh --signed-app "/path/to/signed/Mowen.app"
```

此模式验证现有应用的签名和包标识，保留应用签名，使用 Developer ID 为压缩后的 DMG 签名。不提交公证。输出为 `dist/Mowen-signed-universal.dmg` 和同名 `.sha256`。macOS 可能会阻止首次打开。发布时应注明未公证。如果改名，请以最终文件名重新生成校验文件。

## 正式打包

准备带私钥的 Developer ID Application 证书和一个已通过 Apple 验证的 notarytool 凭据。将实际身份名称与钥匙串配置名称放入环境变量。不要将私钥、密码或 API 凭据写入仓库。

```bash
export MOWEN_SIGN_IDENTITY="Developer ID Application: Your Team (TEAMID)"
export MOWEN_NOTARY_PROFILE="mowen-notary"
bash scripts/package-macos.sh
```

脚本先为两种架构分别编译 Rust 和 Swift，合并可执行文件，启用 Hardened Runtime 和时间戳签名。先公证应用并装订票据，再创建、签名、公证 DMG 并装订票据。通过 Gatekeeper 检查、磁盘校验和只读挂载检查后输出 `dist/Mowen-universal.dmg` 与同名 `.sha256` 文件。不要分发中间产物或复用上次构建留下的旧文件。

### GitHub Actions 正式发布

将 Info.plist 版本和更新记录合入 main 后，在该提交上推送正式标签 `vX.Y.Z`。标签必须匹配应用版本且高于当前正式版。GitHub 自动在 main 上运行签名、公证和发布，发布前再次检查标签和主线提交。任一步失败都不会发布新包。普通推送、Beta 标签和 PR 不触发正式发布。

也可从 [Notarized macOS image](https://github.com/Yunz93/Mowen/actions/workflows/release.yml) 选择 main，留空标签并勾选 `publish`，一次完成签名、公证、创建新标签和发布。默认不勾选时仅验证构建。两种发布方式任选其一。

云端使用 [release 环境](https://github.com/Yunz93/Mowen/settings/environments)，仅允许 main。使用专用 Developer ID Application 证书及 App Store Connect 团队密钥。不要上传日常签名身份。把以下五项作为该环境的 Secrets 单独配置，禁止写入代码、构件或日志。

| 名称 | 内容 |
| --- | --- |
| MOWEN_P12_BASE64 | 含专用证书及对应私钥的加密 P12 文件的 Base64 |
| MOWEN_P12_PASSWORD | 上述 P12 的独立随机口令 |
| MOWEN_ASC_KEY_BASE64 | 公证用团队 API 密钥 P8 文件的 Base64 |
| MOWEN_ASC_KEY_ID | Key ID |
| MOWEN_ASC_ISSUER_ID | Issuer ID |

工作流从临时钥匙串中选择本团队唯一有效的 Developer ID Application 身份。先签名内置 Pi 原生模块和 Node，再签名应用。Node 只申请 JIT 权限。应用及 DMG 分别要求 Apple 返回 Accepted、装订有效并通过 Gatekeeper。签名或公证失败即停止。独立的发布任务只读取已验证产物，不接触签名密钥。用 `bash scripts/test-notarize-macos.sh` 在不访问 Apple 的情况下检查失败分支。

## 干净 Mac 验收清单

1. 用浏览器下载候选正式包，在无开发环境、无历史配置的标准账户中拖入应用程序。分别检查 Apple 芯片和 Intel Mac 启动时的系统提示，确认无须终端命令。
2. 跳过引导，写一条消息，点发送后取消，确认草稿保留。重新连接，检查错误密钥、余额不足、断网、取消验证、正常回复与密钥保存。确认验证短句未出现在会话中。
3. 重启恢复最近对话，切换标准与 Mini 窗口，切换服务商时检查密钥不会带到新地址。验证深浅色、降低透明度和 VoiceOver 按钮读法。
4. 在无全局 Node.js 和 Pi 的环境中检查内置版本、模型目录、会话恢复、扩展安装、工具审批与停止，确认不改 shell 配置。

## 应用内更新

正式签名打包会同时生成以下四个文件。与 DMG 一起上传到同一个 GitHub 正式 Release，标签为应用的 `vX.Y.Z`。更新面板按最新正式标签定位资源，缺失或校验失败时停止，不执行远程安装脚本。

- `Mowen-X.Y.Z-universal.zip` 和同名 `.sha256` 包含签名应用及摘要。
- `Mowen-Pi-A.B.C-api1-universal.zip` 和 `Mowen-Pi-api1.json` 包含独立签名引擎及兼容信息。版本来自 Pi 的 package.json，必须匹配签名元数据。

独立发布 Pi 时，先在隔离环境准备锁定依赖的完整通用运行时，验证当前 Swift 管理端及 Rust 工作进程的兼容性。使用现有 Developer ID 环境变量 `MOWEN_SIGN_IDENTITY` 执行 `bash scripts/package-updates.sh --engine /path/to/Pi`。先上传新的 Pi ZIP，再替换最新正式版对应的 JSON。协议不兼容时需升级 API 编号，旧版客户端不能复用该包。应用内置版本保留为回退。

本地可执行 `bash scripts/package-updates.sh --test dist/Mowen.app` 检查打包。测试文件只写入 `.build/test-updates`，不能上传为正式更新。

## 许可证和对应源码

运行 `bash scripts/test-bundle-notices.sh` 检查授权文件和源码链接。发布前从已推送的干净提交构建，确认公开仓库可访问该提交。应用和独立引擎包的 `Contents/Resources/` 应包含 `LICENSE`、`NOTICE`、`BRANDING.md` 和 `SOURCE.txt`。检查源码链接能打开，并与构建提交对应。若包含未提交改动或没有 Git 元数据，脚本会标记为本地构建。分发者须另行提供实际对应的源码和获取方式。衍生版本请改用自己的源码地址和品牌。

独立打包 Pi 时，使用该提交中的 `backend/pi-admin.mjs`。保留 `Pi/LICENSE`、`Pi/PI-LICENSE`、终端组件及其他依赖的许可证。不得用墨问的授权文件覆盖第三方声明。

## Beta 预发布

在 Info.plist 中保留三段数字版本，递增构建号，用字符串 MowenBeta 标记正整数序号。正式版必须移除该键。用 `bash scripts/release-version.sh Resources/Info.plist` 核对版本。Beta 只能从 main 运行未勾选 publish 的签名工作流，禁止走正式发布。下载该提交的六件套，检查签名、公证、架构、版本和摘要后，用对应提交创建 GitHub 预发布。使用全新标签 `vX.Y.Z-beta.N` 和 `--prerelease --latest=false`，不得替换已发布素材。

核对公开资产及其 SHA-256 后执行下列命令。仅将生成的 releases.json 以普通快进提交发布到独立 updater-index 分支。撤回版本后使用留存的已验证标签重新生成。核对公开索引、正式版 latest 和两条应用内更新路径。

```bash
gh api --paginate --slurp 'repos/Yunz93/Mowen/releases?per_page=100' | node scripts/update-index.mjs v2.0.0-beta.1 > dist/releases.json
```

首次安装 Beta 从对应预发布页下载已公证的 DMG。正式版安装脚本保留原规则。应用内「接收 Beta 更新」默认关闭，开启后额外比较索引中的正式版及 Beta，只从原仓库的对应标签下载并核对签名。关闭后不降级。Pi 引擎继续使用独立的正式版本号。
