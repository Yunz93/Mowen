// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct GitOriginEditor: View {
    let git: WorkspaceGit
    let origin: GitOrigin
    @State private var draft: String
    @State private var saving = false
    @State private var failure: String?
    @FocusState private var focused: Bool
    @Environment(\.inkPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    init(git: WorkspaceGit, origin: GitOrigin) {
        self.git = git
        self.origin = origin
        _draft = State(initialValue: origin.redacted ? "" : origin.address)
    }

    var body: some View {
        let validation = Result { try GitOrigin.validate(draft) }
        let valid = (try? validation.get()).map { $0 != origin.address || origin.redacted } ?? false
        ActionDialog(title: tr("设置远端地址"), symbol: "network", confirm: tr("保存"),
                     enabled: valid && !origin.multiple && !saving, defaultAction: true, action: save) {
            Label {
                Text(verbatim: git.root.path).lineLimit(2).truncationMode(.middle).help(git.root.path)
            } icon: { Image(systemName: "folder") }
            .font(.callout).foregroundStyle(palette.muted)
            VStack(alignment: .leading, spacing: 6) {
                Text("origin").font(.inkCode(12))
                TextField("git@github.com:owner/repo.git", text: $draft)
                    .textFieldStyle(.plain).inkField().focused($focused)
                    .accessibilityLabel(tr("远端地址"))
                    .disabled(origin.multiple)
                    .onChange(of: draft) { failure = nil }
                if origin.multiple {
                    Text(tr("origin 配置了多个地址，请在终端修改。")).foregroundStyle(palette.warning)
                } else if let failure {
                    Text(failure).foregroundStyle(palette.warning)
                } else if !draft.isEmpty, case .failure(let error) = validation {
                    Text(error.localizedDescription).foregroundStyle(palette.warning)
                } else if origin.redacted {
                    Text(tr("原地址含隐藏信息，保存会替换完整地址。")).foregroundStyle(palette.warning)
                }
            }
            if origin.separatePush {
                Text(tr("已单独配置推送地址，保存不会修改它。")).foregroundStyle(palette.warning)
            }
            Text(tr("只更新本地仓库配置，不会自动拉取或推送。")).font(.callout).foregroundStyle(palette.muted)
        }
        .onAppear { focused = true }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        guard !saving else { return }
        saving = true
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { [git, draft, origin] in
                    try git.setOrigin(draft, expected: origin)
                }.value
                dismiss()
            } catch {
                failure = error.localizedDescription
                saving = false
            }
        }
    }
}
