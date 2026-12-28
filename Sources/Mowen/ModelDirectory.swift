// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

@MainActor
@Observable
final class ModelDirectory {
    enum Phase: Equatable {
        case waiting, loading, ready, empty, failed(String)
    }

    private(set) var phase = Phase.waiting
    private(set) var entries: [PiCatalog.Entry] = []
    var selected = ""
    var selection: PiCatalog.Entry? { entries.first { $0.id == selected } }
    @ObservationIgnored private var task: Task<Void, Never>?

    func reset() {
        task?.cancel()
        task = nil
        entries = []
        selected = ""
        phase = .waiting
    }

    func request(_ runtime: PiRuntime, account: String, provider: String = "", oauth: Bool = false,
                 input: String, preferred: String) {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        load(preferred: preferred) {
            let token = try oauth ? "" : (key.isEmpty ? Keychain.read(account) : key)
            guard oauth || !token.isEmpty else { throw SetupError("请先粘贴 API 密钥。") }
            do {
                return try await runtime.availableModels(provider: provider, oauth: oauth, key: token,
                                                         endpoint: provider.isEmpty ? account : nil)
            } catch let error as SetupError {
                // Only a rejection of the still-active key invalidates its receipts.
                // A failed replacement or denied directory permission must not.
                if !Task.isCancelled, !oauth, key.isEmpty, error.key == "认证失败，请检查 API 密钥。",
                   (try? Keychain.read(account)) == token {
                    try? VerifiedModels(runtime).forget(account: account, oauth: false)
                }
                throw error
            }
        }
    }

    func load(preferred: String, fetch: @escaping @MainActor () async throws -> [PiCatalog.Entry]) {
        reset()
        phase = .loading
        task = Task {
            do {
                try Task.checkCancellation()
                let models = try await fetch()
                try Task.checkCancellation()
                var ids = Set<String>()
                entries = models.filter { ids.insert($0.id).inserted }
                selected = ids.contains(preferred) ? preferred : (entries.first?.id ?? "")
                phase = entries.isEmpty ? .empty : .ready
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
            task = nil
        }
    }
}

struct DirectoryStatus: View {
    let phase: ModelDirectory.Phase
    var body: some View {
        Group {
            switch phase {
            case .waiting: Text(tr("输入密钥后点「加载模型」。验证成功后，密钥保存在本机钥匙串。"))
            case .loading: ProgressView(tr("正在加载可用模型…")).controlSize(.small)
            case .empty: Text(tr("当前凭据下没有可用的对话模型。"))
            case .failed(let message): Text(message)
            case .ready: EmptyView()
            }
        }
        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
