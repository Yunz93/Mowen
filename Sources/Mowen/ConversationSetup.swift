// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct ConversationSetup: View {
    let store: ChatStore
    @Bindable var draft: CreationDraft
    let manageBots: () -> Void
    let cancel: () -> Void
    let created: () -> Void
    @Environment(\.inkPalette) private var p
    private var bots: [BotProfile] { store.library.bots ?? [] }

    var body: some View {
        GeometryReader { area in
            form(width: min(610, max(0, area.size.width - 36)))
                .frame(width: area.size.width, height: area.size.height)
        }
        .onChange(of: bots, initial: true) { _, value in draft.refreshBots(value) }
        .foregroundStyle(p.ink)
    }

    private func form(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 21) {
                    let layout = width >= 390 ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                                              : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                    layout { groupName; leader }
                    destination
                    team
                }
                .padding(.vertical, 24).padding(.horizontal, 4)
                .frame(width: width, alignment: .leading).frame(maxWidth: .infinity)
            }.scrollBounceBehavior(.basedOnSize)
            VStack(alignment: .leading, spacing: 10) {
                InkRule()
                if let issue = draft.issue { PanelNote(text: issue, warning: true) }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { summary.fixedSize(); Spacer(); actions.fixedSize() }
                    VStack(alignment: .leading, spacing: 8) {
                        summary
                        HStack { Spacer(); actions }
                    }
                }
            }.frame(width: width).padding(.bottom, 18)
        }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).fontWeight(.medium)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var destination: some View {
        field("工作目录（可选）") {
            WorkingDirectoryMenu(projects: store.library.projects, selected: draft.destination.folder?.directory, group: true) { url, id in
                draft.choose(url, library: store.library, project: id)
            }
            if let issue = draft.folderError {
                PanelNote(text: issue, warning: true)
            } else if let folder = draft.destination.folder {
                Text(verbatim: WorkingDirectoryMenu.shortPath(folder.directory))
                    .lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(p.muted)
                    .help(folder.directory)
            }
        }
    }

    private var team: some View {
        VStack(alignment: .leading, spacing: 19) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("群成员").fontWeight(.medium)
                    Text("已选 \(draft.members.count) 人").foregroundStyle(p.muted).font(.callout)
                    Spacer()
                    if !bots.isEmpty {
                        Button(action: manageBots) {
                            Label("管理 Bot", systemImage: "person.crop.square")
                        }.buttonStyle(.plain).foregroundStyle(p.accent)
                    }
                }
                if bots.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("从推荐团队开始").fontWeight(.medium)
                        Text("产品经理、工程师、交互设计师将使用当前模型。添加后可自由调整成员与主理人。")
                            .font(.callout).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
                        Button("添加并选中推荐成员") { draft.addRecommended(to: store) }
                    }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(p.bubble, in: RoundedRectangle(cornerRadius: 12))
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 156), spacing: 10)], spacing: 10) {
                        ForEach(bots) { member($0) }
                    }
                }
            }
            DisclosureGroup("群目标（可选）", isExpanded: $draft.showGoal) {
                TextField("希望这个团队一起完成什么？", text: $draft.goal, axis: .vertical)
                    .lineLimit(2...5).inkField().padding(.top, 6)
            }.disclosureGroupStyle(InkDisclosureStyle())
            PanelNote(text: "新群默认仅与主理人对话。创建后可在群设置中调整权限。")
        }
    }

    private var groupName: some View {
        field("群名称") { TextField("例如，应用开发组", text: $draft.name).frame(height: 24).inkField() }
    }

    private var leader: some View {
        field("主理人") {
            let selected = bots.first { $0.id == draft.lead }
            chooser(selected?.name ?? "请选择主理人", symbol: "crown", label: "主理人") {
                bots.filter { draft.members.contains($0.id) }.map { bot in
                    InkMenuItem(bot.name, selected: draft.lead == bot.id, detail: bot.role) { draft.lead = bot.id }
                }
            }.disabled(draft.members.isEmpty)
        }
    }

    private func chooser(_ text: String, symbol: String, label: String,
                         items: @escaping () -> [InkMenuItem]) -> some View {
        InkMenu(width: 292, items: items) {
            HStack(spacing: 9) {
                Image(systemName: symbol).foregroundStyle(p.accent)
                Text(text).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(p.muted)
            }.padding(.horizontal, 11).frame(height: 36).contentShape(Rectangle()).inkSurface(9)
        }.buttonStyle(.plain)
            .accessibilityLabel(label).accessibilityValue(text)
    }

    private func member(_ bot: BotProfile) -> some View {
        let selected = draft.members.contains(bot.id)
        let unavailable = bot.capability?.available == false
        return Button { draft.toggle(bot.id) } label: {
            HStack(spacing: 9) {
                BotAvatar(bot: bot, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(bot.name).fontWeight(.medium)
                    Text(unavailable ? "暂停接单" : bot.role).font(.caption).foregroundStyle(p.muted)
                }.lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? p.accent : p.muted)
            }
            .padding(11).contentShape(Rectangle())
            .background(selected ? p.accent.opacity(0.07) : p.paper, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? p.accent.opacity(0.55) : p.rule))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).help(bot.name + " · " + bot.role)
    }

    private var summary: some View {
        Label(draft.folderName.map { "归入「\($0)」" } ?? "独立群聊",
              systemImage: draft.folderName == nil ? "person.2" : "folder")
            .lineLimit(1).truncationMode(.middle).font(.callout).foregroundStyle(p.muted)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button("取消", action: cancel).buttonStyle(DialogButtonStyle(kind: .cancel)).keyboardShortcut(.cancelAction)
            if bots.isEmpty {
                Button("创建首个 Bot", action: manageBots).buttonStyle(DialogButtonStyle(kind: .primary))
            } else {
                Button(draft.members.isEmpty ? "请先选择成员" : draft.lead == nil ? "请选择主理人" : "创建群聊") {
                    if draft.submit(to: store) { created() }
                }.buttonStyle(DialogButtonStyle(kind: .primary))
                    .disabled(draft.submitting || draft.folderError != nil || draft.members.isEmpty || draft.lead == nil)
            }
        }
    }
}

struct WorkingDirectoryMenu: View {
    let projects: [LocalProject]
    var selected: String?
    var group = false
    let choose: (URL?, UUID?) -> Void
    @Environment(\.inkPalette) private var palette

    static func shortPath(_ path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.count > 3 ? "…/" + parts.suffix(2).joined(separator: "/") : path
    }

    private var label: String {
        selected.map { URL(fileURLWithPath: $0).lastPathComponent } ?? (group ? "选择文件夹" : tr("选择工作目录"))
    }

    var body: some View {
        InkMenu(width: 306, items: items) {
            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(palette.accent)
                Text(verbatim: label).lineLimit(1).truncationMode(.middle)
                if group { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
            .padding(.horizontal, group ? 11 : 8).frame(height: group ? 36 : 28)
            .inkSurface(9)
        }
        .buttonStyle(.plain).accessibilityLabel("工作目录").accessibilityValue(label)
        .help(selected ?? "选择文件夹后自动归入对应项目，不会更改文件夹信任。")
    }

    private func items() -> [InkMenuItem] {
        var rows = [InkMenuItem("选择文件夹…", symbol: "folder.badge.plus") {
            DispatchQueue.main.async {
                let picker = NSOpenPanel()
                picker.canChooseDirectories = true
                picker.canChooseFiles = false
                picker.canCreateDirectories = true
                picker.allowsMultipleSelection = false
                picker.prompt = tr("选择文件夹")
                picker.message = group ? "创建群聊时自动归入对应项目。" : "当前对话将归入对应项目，切换目录会结束当前终端。"
                if picker.runModal() == .OK, let url = picker.url { choose(url, nil) }
            }
        }]
        if group {
            rows.append(InkMenuItem("独立群聊", selected: selected == nil, symbol: "person.2") { choose(nil, nil) })
        }
        if !projects.isEmpty { rows.append(.divider) }
        rows += projects.map { project in
            InkMenuItem(project.name, selected: selected == project.directory, help: project.directory,
                        symbol: project.trusted ? "checkmark.shield" : "folder", detail: Self.shortPath(project.directory)) {
                choose(URL(fileURLWithPath: project.directory), project.id)
            }
        }
        return rows
    }
}
