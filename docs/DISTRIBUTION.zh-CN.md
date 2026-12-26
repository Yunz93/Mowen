# 墨问 macOS 安装包

## 本机与内部验证

使用 macOS、Xcode 26、Rust stable。先安装两个编译目标。单架构开发构建可继续使用 `bash scripts/build-macos.sh`。

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
bash scripts/package-macos.sh --test
```

测试产物为 `dist/Mowen-test-universal.dmg`，仅使用临时签名，不能作为公证版发给普通用户。CI 在 macOS 26 生成这一包。CI 还会读取应用内置 Pi 目录并验证模型列表。可在 Mac 上单独运行 `MOWEN_PI_RUNTIME="$PWD/dist/Mowen.app/Contents/Resources/Pi" swift test --filter testEmbeddedCatalogAndPackages`。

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
