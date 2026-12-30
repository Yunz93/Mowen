// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

extension ExtensionScope {
    var label: String {
        guard enabled else { return tr("停用") }
        return projects == nil ? tr("全部会话") : tr("仅指定项目")
    }
}

struct ExtensionScopeEditor: View {
    private enum Mode { case disabled, projects, all }
    let name: String
    let projects: [LocalProject]
    let compact: Bool
    let save: (ExtensionScope) -> Void
    @State private var mode: Mode
    @State private var selected: Set<UUID>

    init(name: String, scope: ExtensionScope, projects: [LocalProject], compact: Bool,
         save: @escaping (ExtensionScope) -> Void) {
        self.name = name
        self.projects = projects
        self.compact = compact
        self.save = save
        _mode = State(initialValue: !scope.enabled ? .disabled : scope.projects == nil ? .all : .projects)
        _selected = State(initialValue: (scope.projects ?? []).intersection(projects.map(\.id)))
    }

    var body: some View {
        ActionDialog(title: tr("加载范围"), symbol: "shield", confirm: tr("保存"),
                     enabled: mode != .projects || !selected.isEmpty, compact: compact, action: {
            save(ExtensionScope(enabled: mode != .disabled, projects: mode == .all ? nil : selected))
        }) {
            DialogDetail(name)
            InkChoice(title: tr("范围"), selection: $mode, options: [.disabled, .projects, .all],
                      segmented: true, compact: compact) {
                switch $0 {
                case .disabled: tr("停用")
                case .projects: tr("仅指定项目")
                case .all: tr("全部会话")
                }
            }
            if mode == .projects {
                if projects.isEmpty { Text(tr("请先在对话中选择工作目录。")) }
                ForEach(projects) { project in
                    Toggle(isOn: Binding(get: { selected.contains(project.id) }, set: {
                        if $0 { selected.insert(project.id) } else { selected.remove(project.id) }
                    })) {
                        Text(verbatim: project.directory).lineLimit(1).truncationMode(.middle).help(project.directory)
                    }.toggleStyle(.checkbox)
                }
            }
            Text(tr("更改从下一轮生效。范围仅决定是否加载，工具审批不变。扩展可以执行本机代码或联网，仅启用可信来源。")).font(.caption)
        }
    }
}
