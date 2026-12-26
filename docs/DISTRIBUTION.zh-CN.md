# 墨问 macOS 安装包

## v1.0.2 临时安装脚本

[安装脚本](../scripts/install-macos.sh)仅适用于 v1.0.2 的 LZMA 通用包。一键安装通过 GitHub 获取[启动脚本](../install.sh)，再从官网下载实际安装脚本。如果官网返回 403、超时或内容校验失败，启动脚本自动改从 GitHub 对应版本标签下载。两个来源均无法提供匹配 SHA-256 的脚本时停止。脚本启动后默认从 GitHub 下载 DMG。已下载对应 DMG 时，可在仓库根目录运行以下命令。

```bash
bash scripts/install-macos.sh --dmg "$HOME/Downloads/Mowen-1.0.2-universal.dmg"
```

脚本校验固定 SHA-256、Developer ID 团队、应用标识和版本，保留系统安全设置。若 Gatekeeper 拒绝，脚本只接受已知的未公证判定。安装目录为 `~/Applications`，同名应用或符号链接存在时停止。仅对验证过的 DMG 副本和待安装应用清除下载隔离标记，保留原件及其他扩展属性，并再次校验应用签名。安装后自动启动。设置 `OPEN_APP=0` 可跳过启动。启动失败且系统复核返回未公证时，脚本会打开「隐私与安全性」，由用户决定是否放行。出现恶意软件、应用损坏或自动移入废纸篓提示时请停止安装。

维护时运行 `bash scripts/test-install-macos.sh` 检查异常输入和防覆盖行为。附加已签名 DMG 的路径可在临时主目录中验证实际安装。更换安装包时需重新核对摘要和签名，同步更新 `scripts/install-macos.sh` 和官网的 `static/mowen/install.sh`。根目录 `install.sh` 的版本和摘要必须与发布标签中的安装脚本一致。用 `shasum -a 256 scripts/install-macos.sh` 计算脚本摘要。上线后用以下命令确认网站返回的脚本与仓库内容一致。

```bash
curl -fsSL https://mowen.yunz93.dev/install.sh | cmp - scripts/install-macos.sh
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

也可在合入 main 后手动运行 `Notarized macOS image`。工作流仅上传 Actions 构件，不创建 Release。为 release 环境限制受信任的 main 分支，设置以下 GitHub Secrets。

| 名称 | 内容 |
| --- | --- |
| MOWEN_SIGN_IDENTITY | 完整 Developer ID Application 签名身份 |
| MOWEN_P12_BASE64 | 含证书和私钥的 p12 的 Base64 |
| MOWEN_P12_PASSWORD | p12 密码 |
| MOWEN_ASC_KEY_BASE64 | App Store Connect 团队密钥 p8 的 Base64 |
| MOWEN_ASC_KEY_ID | 密钥 ID |
| MOWEN_ASC_ISSUER_ID | 团队签发者 ID |

## 干净 Mac 验收清单

1. 用浏览器下载候选正式包，在无开发环境、无历史配置的标准账户中拖入应用程序。分别检查 Apple 芯片和 Intel Mac 启动时的系统提示，确认无须终端命令。
2. 跳过引导，写一条消息，点发送后取消，确认草稿保留。重新连接，检查错误密钥、余额不足、断网、取消验证、正常回复与密钥保存。确认验证短句未出现在会话中。
3. 重启恢复最近对话，切换标准与 Mini 窗口，切换服务商时检查密钥不会带到新地址。验证深浅色、降低透明度和 VoiceOver 按钮读法。
4. 在无全局 Node.js 和 Pi 的环境中检查内置版本、模型目录、会话恢复、扩展安装、工具审批与停止，确认不改 shell 配置。
