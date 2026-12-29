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

struct AutomaticUnlockRow: View {
    @Binding var remember: Bool
    @Environment(\.inkPalette) private var palette

    var body: some View {
        Toggle(isOn: $remember) {
            Label(tr("在此 Mac 上自动解锁"), systemImage: "lock.open")
                .labelStyle(SettingsLabelStyle()).fontWeight(.medium)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.switch).tint(palette.accent).frame(minHeight: 40)
    }
}

struct KeyStorageDialog: View {
    let vault: APIKeyVault
    let compact: Bool
    let prompt: KeyStoragePrompt
    let account: String?
    let resume: Bool
    let apply: (KeyStorage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choice: KeyStorage
    @State private var password = ""
    @State private var confirmation = ""
    @State private var remember = false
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
            return vault.exists ? tr("本机所有加密密钥共用主密码。")
                : tr("请设置独立主密码，至少 8 个字符。忘记后无法找回加密密钥。")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            DialogHeading(title: prompt.failure == nil ? tr("密钥存储") : tr("钥匙串不可用"),
                          symbol: "lock.shield", compact: compact)
            ViewThatFits(in: .vertical) {
                fields.fixedSize(horizontal: false, vertical: true)
                ScrollView { fields }.frame(height: compact ? 270 : 370)
            }
            PanelActions(confirm: confirmTitle, enabled: !needsPassword || !password.isEmpty,
                         defaultAction: true, busy: unlocking != nil, action: submit)
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth)
        .frame(maxHeight: compact ? 390 : 520)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(unlocking != nil)
        .onChange(of: choice) { password = ""; confirmation = ""; remember = false; error = "" }
        .onDisappear { unlocking?.cancel(); password = ""; confirmation = "" }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            if let failure = prompt.failure { PanelNote(text: failure, warning: true) }
            PanelGroup {
                VStack(alignment: .leading, spacing: 8) {
                    if !prompt.unlockOnly {
                        InkChoice(title: tr("密钥存储"), selection: $choice,
                                  options: prompt.failure == nil ? KeyStorage.allCases : [.encrypted, .session],
                                  segmented: true, compact: compact) { $0.title }
                    }
                    PanelNote(text: explanation)
                }.padding(.vertical, compact ? 9 : 12)
                if needsPassword {
                    InkRule()
                    PanelInput(title: tr("主密码"), symbol: "key", prompt: tr("输入主密码"),
                               compact: compact, secure: true, text: $password)
                    if !vault.exists {
                        InkRule()
                        PanelInput(title: tr("确认主密码"), symbol: "checkmark.shield", prompt: tr("再次输入"),
                                   compact: compact, secure: true, text: $confirmation)
                    }
                }
            }
            if choice == .encrypted && (needsPassword || remember) {
                PanelGroup {
                    AutomaticUnlockRow(remember: $remember)
                    PanelNote(text: tr("将解锁密钥保存到系统钥匙串。可在「模型配置」中关闭。"))
                        .padding(.leading, 28).padding(.bottom, compact ? 9 : 12)
                }
            }
            if !error.isEmpty { PanelNote(text: error, warning: true) }
        }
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
                if remember && choice == .encrypted { try vault.rememberUnlock(using: Keychain.rememberUnlock) }
                dismiss()
                apply(choice)
            } catch { self.error = error.localizedDescription }
        }
    }
}
