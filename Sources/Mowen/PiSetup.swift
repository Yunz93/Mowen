import SwiftUI
import AppKit
import ChatCore

@MainActor
struct PiSetup: View {
    @Environment(\.inkPalette) private var palette
    let compact: Bool
    let done: () -> Void
    @State private var executable: URL?
    @State private var task: Task<Void, Never>?
    @State private var progress = ""
    @State private var failure = ""
    @State private var copied = false
    @State private var installed = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 16) {
            HStack(spacing: 10) {
                Image(systemName: "terminal").font(.title2).foregroundStyle(palette.accent)
                Text("Pi 命令行工具").font(.inkTitle(20))
                Spacer()
                Text("可选").foregroundStyle(palette.muted)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Pi 是在终端中使用的编程助手。墨问聊天无需安装 Pi，两者的账号和密钥相互独立。")
                    if let url = executable {
                        Label(installed ? "已安装并验证 Pi \(PiInstaller.version)" : "已找到 Pi 命令，保留现有安装",
                              systemImage: "checkmark.circle")
                        Text(url.path).font(.callout.monospaced()).textSelection(.enabled)
                        if PiInstaller().isManaged(url) {
                            Button("在终端启动 Pi") { launch(url) }.buttonStyle(.borderedProminent)
                            Text("启动后输入 /login 连接服务。也可以复制启动命令，在指定目录的终端中运行。")
                        } else {
                            Text("确认程序来源可信后，打开「终端」，粘贴启动命令并回车。首次使用时输入 /login 连接服务。")
                        }
                        Text("Pi 能操作当前目录的文件，请在可信目录使用。").foregroundStyle(palette.muted)
                        HStack {
                            Button(copied ? "已复制" : "复制启动命令") {
                                let path = url.path.replacingOccurrences(of: "'", with: "'\\''")
                                NSPasteboard.general.clearContents()
                                copied = NSPasteboard.general.setString("'\(path)'", forType: .string)
                            }
                            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("从 nodejs.org 下载并校验 Node.js 24", systemImage: "arrow.down.circle")
                            Label("从 npm 安装 Pi \(PiInstaller.version) 和固定版本依赖", systemImage: "shippingbox")
                            Label("验证版本，安装到当前用户目录", systemImage: "checkmark.seal")
                        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).floatingSurface(16)
                        Text("不需要管理员密码，不修改系统 PATH。文件位于 ~/Library/Application Support/MowenChat/Pi。")
                            .foregroundStyle(palette.muted)
                    }
                    if let url = URL(string: "https://pi.dev/") { Link("查看 Pi 官方说明 ↗", destination: url) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            if !failure.isEmpty { Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if task != nil {
                    ProgressView().controlSize(.small)
                    Text(progress)
                    Spacer()
                    Button("取消安装") { task?.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("返回") { done() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("重新检测") { detect() }
                    if executable == nil {
                        Button(failure.isEmpty ? "安装 Pi" : "重试安装") { install() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .padding(compact ? 14 : 24)
        .frame(width: compact ? 326 : 460, height: compact ? 345 : 416)
        .interactiveDismissDisabled(task != nil)
        .onAppear { detect() }
        .onDisappear { task?.cancel() }
    }

    private func launch(_ url: URL) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            failure = "未找到终端，请复制启动命令。"
            return
        }
        failure = ""
        NSWorkspace.shared.open([url], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if error != nil {
                Task { @MainActor in failure = "无法打开终端，请复制启动命令。" }
            }
        }
    }

    private func detect() {
        failure = ""; copied = false; installed = false
        executable = PiInstaller().detect()
    }

    private func install() {
        guard task == nil else { return }
        failure = ""
        progress = "准备安装"
        task = Task { @MainActor in
            defer { task = nil }
            do {
                executable = try await PiInstaller().install { progress = $0 }
                installed = true
            } catch is CancellationError { failure = "已取消，临时文件已清理。" }
            catch { failure = error.localizedDescription }
        }
    }
}
