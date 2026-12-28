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
    // A local save can fail after the provider has already billed verification.
    // Scope the retry to this selection and keep only the credential fingerprint.
    struct PendingSave: Equatable {
        let service: Service
        let chat: UUID
        let fingerprint: Data
    }

    private(set) var pendingSave: PendingSave?
    var selected = "" {
        didSet { if selected != oldValue { pendingSave = nil } }
    }
    var selection: PiCatalog.Entry? { entries.first { $0.id == selected } }
    @ObservationIgnored private var task: Task<Void, Never>?

    func verifyAndSave(_ candidate: PendingSave, hasNewKey: Bool,
                       verify: () async throws -> Void, save: () throws -> Void) async throws {
        let canRetry = hasNewKey && !candidate.service.oauth
        if let pendingSave {
            guard canRetry, pendingSave == candidate else {
                self.pendingSave = nil
                throw SetupError("凭据已变化，请重新验证。")
            }
        } else {
            try await verify()
        }
        try Task.checkCancellation()
        if canRetry { pendingSave = candidate }
        try save()
        pendingSave = nil
    }

    func reset() {
        task?.cancel()
        task = nil
        pendingSave = nil
        entries = []
        selected = ""
        phase = .waiting
    }

    func request(_ store: ChatStore, storage: KeyStorage, account: String, provider: String = "", oauth: Bool = false,
                 input: String, preferred: String) throws {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = try oauth ? "" : (key.isEmpty ? store.vault.token(account, in: storage) : key)
        load(preferred: preferred) {
            guard oauth || !token.isEmpty else { throw SetupError("请先粘贴 API 密钥。") }
            do {
                return try await store.installer.availableModels(provider: provider, oauth: oauth, key: token,
                                                         endpoint: provider.isEmpty ? account : nil)
            } catch let error as SetupError {
                // Only a rejection of the still-active key invalidates its receipts.
                // A failed replacement or denied directory permission must not.
                if !Task.isCancelled, !oauth, key.isEmpty, error.key == "认证失败，请检查 API 密钥。",
                   (try? store.vault.token(account, in: storage)) == token {
                    try? VerifiedModels(store, storage: storage).forget(account: account, oauth: false)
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
            case .waiting: Text(tr("输入密钥后点「加载模型」，验证成功后按所选方式保存。"))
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
