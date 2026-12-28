// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

enum KeyStorage: CaseIterable {
    case keychain, encrypted, session

    var title: String {
        switch self {
        case .keychain: return tr("系统钥匙串")
        case .encrypted: return tr("本地加密")
        case .session: return tr("仅本次使用")
        }
    }
}

extension APIKeyVault {
    func storage(for account: String) -> KeyStorage {
        if session[account] != nil { return .session }
        return contains(account) ? .encrypted : .keychain
    }

    func hasKey(_ account: String, in storage: KeyStorage? = nil) -> Bool {
        switch storage ?? self.storage(for: account) {
        case .keychain: return Keychain.contains(account)
        case .encrypted: return contains(account)
        case .session: return session[account] != nil
        }
    }

    func token(_ account: String, in storage: KeyStorage? = nil) throws -> String {
        switch storage ?? self.storage(for: account) {
        case .keychain: return try Keychain.read(account)
        case .encrypted: return try read(account)
        case .session: return session[account] ?? ""
        }
    }

    func replace(_ account: String, with value: String, in storage: KeyStorage, replacing: Bool) throws {
        switch storage {
        case .keychain:
            if value.isEmpty { try Keychain.remove(account) }
            else { try Keychain.save(value, for: account, replacing: replacing) }
        case .encrypted: try write(value.isEmpty ? nil : value, account: account)
        case .session: session[account] = value.isEmpty ? nil : value
        }
    }

    func activate(_ storage: KeyStorage, account: String) throws {
        if storage == .session { return }
        if storage == .keychain && contains(account) { try write(nil, account: account) }
        session[account] = nil
        sessionReceipts[account] = nil
    }
}

struct KeyStoragePrompt: Identifiable {
    let id = UUID()
    let initial: KeyStorage
    var failure: String? = nil
    var unlockOnly = false
}

struct KeyStorageDialog: View {
    let vault: APIKeyVault
    let compact: Bool
    let prompt: KeyStoragePrompt
    let account: String?
    let resume: Bool
    let apply: (KeyStorage) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inkPalette) private var palette
    @State private var choice: KeyStorage
    @State private var password = ""
    @State private var confirmation = ""
    @State private var error = ""
    @State private var unlocking: Task<Void, Never>?

    init(vault: APIKeyVault, compact: Bool, prompt: KeyStoragePrompt, account: String? = nil,
         resume: Bool = false, apply: @escaping (KeyStorage) -> Void) {
        self.vault = vault
        self.compact = compact
        self.prompt = prompt
        self.account = account
        self.resume = resume
        self.apply = apply
        _choice = State(initialValue: prompt.initial)
    }

    private var switchingBack: Bool {
        choice == .keychain && account.map(vault.contains) == true
    }

    private var needsPassword: Bool {
        (choice == .encrypted || switchingBack) && !vault.unlocked
    }

    private var confirmTitle: String {
        if resume && choice == .encrypted { return tr("解锁并发送") }
        if needsPassword { return vault.exists ? tr("解锁") : tr("设置主密码") }
        return tr("使用")
    }

    private var explanation: String {
        switch choice {
        case .session: return tr("退出墨问后清除本次密钥，原有存储不变。")
        case .keychain:
            return switchingBack ? tr("保存到系统钥匙串后移除此账号的加密副本。") : tr("由 macOS 管理，重启后仍可使用。")
        case .encrypted:
            return vault.exists ? tr("本机所有加密密钥共用主密码，每次启动只需解锁一次。")
                : tr("请设置独立主密码，至少 8 个字符。忘记后无法找回加密密钥。")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            DialogHeading(title: prompt.failure == nil ? tr("密钥存储") : tr("钥匙串不可用"),
                          symbol: "lock.shield", compact: compact)
            if let failure = prompt.failure {
                Text(failure).font(.callout).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            if !prompt.unlockOnly {
                InkChoice(title: tr("密钥存储"), selection: $choice,
                          options: prompt.failure == nil ? KeyStorage.allCases : [.encrypted, .session],
                          segmented: true, compact: compact) { $0.title }
            }
            Text(explanation).font(.callout).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
            if needsPassword {
                SecureField(tr("主密码"), text: $password).inkField()
                if !vault.exists {
                    SecureField(tr("确认主密码"), text: $confirmation).inkField()
                }
            }
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(palette.warning) }
            HStack {
                if unlocking != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(DialogButtonStyle(kind: .cancel))
                Button(confirmTitle) { submit() }
                    .keyboardShortcut(.defaultAction).buttonStyle(DialogButtonStyle(kind: .primary))
                    .disabled(needsPassword && password.isEmpty)
            }
        }
        .padding(compact ? 16 : 22).frame(width: compact ? ChatLayout.compactWidth : 432, alignment: .leading)
        .disabled(unlocking != nil)
        .onChange(of: choice) { password = ""; confirmation = ""; error = "" }
        .onDisappear { unlocking?.cancel(); password = ""; confirmation = "" }
    }

    private func submit() {
        guard unlocking == nil else { return }
        if needsPassword && !vault.exists && password != confirmation {
            error = tr("两次输入的主密码不一致。")
            return
        }
        unlocking = Task {
            defer { unlocking = nil }
            do {
                if needsPassword { try await vault.unlock(password) }
                try Task.checkCancellation()
                dismiss()
                apply(choice)
            } catch { self.error = error.localizedDescription }
        }
    }
}
