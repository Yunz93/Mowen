# Developing Mowen

[English overview](../README.md) · [中文概览](../README.zh-CN.md) · [使用指南](USAGE.zh-CN.md) · [签名与公证](DISTRIBUTION.zh-CN.md)

## Build and run

Use macOS 14 or later, Xcode with its command-line tools, Git and a stable Rust toolchain. Xcode 26 enables native glass effects on macOS 26. Earlier supported systems use compatible materials.

From the repository root, run the app bundle so Pi, the terminal and the app resources are available.

```bash
bash scripts/build-macos.sh
open dist/Mowen.app
```

The script builds a Rust static library, links the Swift executable, assembles the bundle and applies an ad hoc signature by default. The first build downloads Node.js and the locked Pi dependencies. No global Pi or Node.js installation is required. Rebuild the bundle after changing Rust or the embedded JavaScript.

## Source layout

| Path | Responsibility |
| --- | --- |
| [Sources/Mowen](../Sources/Mowen) | SwiftUI views, AppKit window integration, terminal, browser and Keychain access |
| [Sources/ChatCore](../Sources/ChatCore) | Conversation state, project workspaces, Git operations and Pi configuration |
| [Sources/CMowen](../Sources/CMowen) | C interface between Swift and the Rust static library |
| [backend/src](../backend/src) | Session persistence, model transport, Pi integration and tool approval rules |
| [Sources/ChatCore/Pi](../Sources/ChatCore/Pi) | Pinned Pi package, lockfile and license |
| [Tests](../Tests) and [backend/fixtures](../backend/fixtures) | Swift tests and local fixtures for model, tool policy and MCP behavior |
| [scripts](../scripts) | Runtime preparation, builds, signing and disk images |

## Run tests

After building the bundle for the current Mac, point the integration tests at its runtime. The Rust tests marked as ignored are run separately. The default test configuration uses local fixtures and requires no personal API keys.

```bash
export MOWEN_PI_RUNTIME="$PWD/dist/Mowen.app/Contents/Resources/Pi"
cargo test --release --locked --manifest-path backend/Cargo.toml
"$MOWEN_PI_RUNTIME/bin/node" --test backend/fixtures/tool-policy.test.mjs backend/fixtures/oauth.test.mjs backend/fixtures/catalog.test.mjs
swift test
cargo test --release --locked --manifest-path backend/Cargo.toml -- --ignored
```

For UI changes, check both appearances, the mini window, keyboard navigation and draft retention. Use a disposable project to exercise Git restore and commit actions. Keep private project files, model credentials and session exports out of test fixtures and screenshots.

### Local endurance and latency

After building the backend, run `MOWEN_SOAK_SECONDS=300 bash scripts/benchmark.sh`. The default duration is 60 seconds. The tests use a temporary database and synthetic data without network requests.

- Rust runs six concurrent streams in a 1,500-chat library. It checks every response after reopening SQLite, rejects late output after cancellation, and checks usage after a model switch and fork.
- Swift groups 1,500 chats and summarizes their model usage over 30 samples in the test configuration.
- Compare `p50_us` and `p95_us` on the same Mac with the same duration, power settings and build profile. The Rust tick includes polling and JSON serialization. Saving, finishing and reopening are timed separately. These metrics do not measure frame rate or provider latency.

## Universal builds

Install both Rust targets, then build the app for Apple silicon and Intel.

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
bash scripts/build-macos.sh --universal
codesign --verify --strict dist/Mowen.app
lipo -archs dist/Mowen.app/Contents/MacOS/Mowen
```

A local build uses ad hoc signing unless a signing identity is configured. The [distribution guide](DISTRIBUTION.zh-CN.md) covers Developer ID signing, notarization and disk image checks. See [CI](../.github/workflows/ci.yml) for the exact build matrix.
