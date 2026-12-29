// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct ProjectPreferences: View {
    let store: ChatStore
    let project: LocalProject
    var compact = false
    @State private var models: [Service] = []
    @State private var service: Service?
    @State private var mode: ToolMode?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inkPalette) private var palette

    private var options: [Service?] {
        var choices: [Service?] = [nil]
        if let original = project.service, !models.contains(original) { choices.append(original) }
        return choices + models.map(Optional.some)
    }

    private func modelName(_ model: Service?) -> String {
        guard let model else { return tr("沿用当前对话的模型") }
        guard models.contains(model) else { return tr("不可用 · %@", model.model) }
        let name = model.customAPI == nil ? model.providerID : (model.url?.host ?? "")
        return name + " · " + model.model + (model.oauth ? " · OAuth" : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            PanelHeader(title: tr("项目偏好"), symbol: "folder", compact: compact) {
                Text(verbatim: project.name).foregroundStyle(palette.muted)
                    .lineLimit(1).truncationMode(.middle).help(project.directory)
            }
            PanelGroup {
                PanelSetting(title: tr("默认模型"), symbol: "cpu", compact: compact) {
                    InkChoice(title: tr("默认模型"), selection: $service, options: options,
                              compact: compact, name: modelName)
                        .help(modelName(service))
                }
                InkRule()
                PanelSetting(title: tr("工具范围"), symbol: "wrench.and.screwdriver", compact: compact) {
                    InkChoice(title: tr("工具范围"), selection: $mode,
                              options: [nil] + ToolMode.allCases.map(Optional.some), compact: compact) {
                        $0?.label ?? tr("跟随默认设置")
                    }
                }
            }
            PanelNote(text: tr("仅对新建的项目对话和工作树生效，不继承完全访问。"))
                .padding(.horizontal, 4)
            if let error { PanelNote(text: error, warning: true) }
            PanelActions(confirm: tr("保存"), action: save)
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth)
        .onAppear {
            service = project.service
            mode = project.mode
            models = VerifiedModels(store).groups(current: store.library.current.service).flatMap(\.services)
        }
    }

    private func save() {
        if let service, !VerifiedModels(store).allows(service) {
            error = tr("当前模型尚未验证或授权已失效。请选择可用模型或重新连接。")
            return
        }
        guard store.savePreferences(project.id, service: service, mode: mode) else {
            error = tr(store.commandError ?? store.storageError ?? "保存模型失败。")
            return
        }
        dismiss()
    }
}
