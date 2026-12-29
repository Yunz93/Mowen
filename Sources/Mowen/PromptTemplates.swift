// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

struct PromptTemplates: View {
    let library: PromptLibrary
    let compact: Bool
    let insert: (String) -> Void
    @Environment(\.inkPalette) private var palette
    @State private var editing: Selection?
    @State private var deleting: Selection?
    @State private var error: String?

    private struct Selection: Identifiable {
        let id = UUID()
        let item: QuickPrompt?
        let project: UUID?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    editing = Selection(item: nil, project: library.project)
                } label: {
                    Label(tr("新建模板"), systemImage: "plus")
                }.buttonStyle(ChoiceButtonStyle(compact: compact)).disabled(library.error != nil)
                Spacer()
                if library.error != nil {
                    Button(tr("重新载入")) { library.reload() }
                }
            }
            if let message = library.error ?? error {
                Text(message).font(.callout).foregroundStyle(.red)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    section(tr("当前项目"), items: library.local, project: library.project)
                    section(tr("所有对话"), items: library.personal)
                    section(tr("内置"), items: library.builtIns)
                }
            }
        }
        .inkSheet(item: $editing) { selection in
            PromptEditor(library: library, item: selection.item, project: selection.project, compact: compact)
        }
        .inkSheet(item: $deleting) { selection in
            if let item = selection.item {
                ActionDialog(title: tr("删除模板？"), symbol: "trash", confirm: tr("删除模板"),
                             destructive: true, compact: compact, action: {
                    deleting = nil
                    do { try library.remove(item, project: selection.project); error = nil }
                    catch { self.error = error.localizedDescription }
                }) {
                    DialogDetail(item.title)
                    Text(tr("已插入草稿的内容不会被删除。"))
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, items: [QuickPrompt], project: UUID? = nil) -> some View {
        if !items.isEmpty {
            Text(title).font(.caption).foregroundStyle(palette.muted).padding(.vertical, 7)
            ForEach(items) { item in
                HStack(alignment: .top, spacing: 6) {
                    Button { insert(item.body) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(verbatim: item.title).font(.inkTitle(13)).lineLimit(1)
                                Spacer(minLength: 0)
                                if let shortcut = item.shortcut {
                                    Text("/" + shortcut).font(.inkCode(12)).foregroundStyle(palette.accent)
                                }
                            }
                            if item.body != item.title {
                                Text(verbatim: item.body).font(.callout).foregroundStyle(palette.muted)
                                    .lineLimit(2).multilineTextAlignment(.leading)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(tr("添加到输入框"))
                    if item.shortcut == nil {
                        InkMenu(compact: compact) {
                            [
                                .init(tr("编辑"), symbol: "pencil") { editing = Selection(item: item, project: project) },
                                .divider,
                                .init(tr("删除模板"), symbol: "trash", destructive: true) { deleting = Selection(item: item, project: project) }
                            ]
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 24, height: 22)
                        }.buttonStyle(.plain)
                            .accessibilityLabel(item.title + tr(" 的操作"))
                    }
                }.padding(.vertical, 9)
                if item.id != items.last?.id { InkRule() }
            }
        }
    }
}

struct PromptEditor: View {
    let library: PromptLibrary
    let item: QuickPrompt?
    let project: UUID?
    let compact: Bool
    @State private var name: String
    @State private var text: String
    @State private var local: Bool
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inkPalette) private var palette

    init(library: PromptLibrary, item: QuickPrompt?, project: UUID?, compact: Bool) {
        self.library = library
        self.item = item
        self.project = project
        self.compact = compact
        _name = State(initialValue: item?.title ?? "")
        _text = State(initialValue: item?.body ?? "")
        _local = State(initialValue: project != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            DialogHeading(title: item == nil ? tr("新建模板") : tr("编辑模板"), symbol: "text.quote", compact: compact)
            if item == nil && project != nil {
                InkChoice(title: tr("使用范围"), selection: $local, options: [true, false],
                          segmented: true, compact: compact) { $0 ? tr("仅当前项目") : tr("所有对话") }
            }
            TextField(tr("模板名称"), text: $name).inkField()
            Text(tr("模板内容")).font(.callout).foregroundStyle(palette.muted)
            LiteralTextEditor(text: $text).padding(8).inkSurface()
                .frame(height: compact ? 94 : 154).accessibilityLabel(tr("模板内容"))
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(tr("取消")) { dismiss() }.buttonStyle(DialogButtonStyle(kind: .cancel))
                    .keyboardShortcut(.cancelAction)
                Button(tr("保存")) {
                    do {
                        try library.save(item, title: name, body: text, project: local ? project : nil)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(DialogButtonStyle(kind: .primary)).keyboardShortcut("s")
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : 432)
        .interactiveDismissDisabled(name != (item?.title ?? "") || text != (item?.body ?? ""))
    }
}
