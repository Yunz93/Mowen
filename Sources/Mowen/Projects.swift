// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

struct ProjectHeading: View {
    let project: LocalProject
    let store: ChatStore
    let collapsed: Bool
    var unsaved = false
    let navigate: (SidebarAction) -> Void
    let archive: () -> Void
    let toggle: () -> Void
    @Environment(\.inkPalette) private var palette
    @State private var confirmTrust = false
    @State private var confirmDetach = false
    @State private var confirmRemoval = false
    @State private var confirmWorktree = false
    @State private var preferences = false

    private var projectActions: [InkMenuItem] {
        [
            .shortcut("新建群聊", symbol: "person.2") { navigate(.group(project.id)) },
            .divider,
            .shortcut(tr("项目偏好"), symbol: "slider.horizontal.3") { preferences = true },
            .shortcut(tr("在访达中打开"), symbol: "folder") {
                NSWorkspace.shared.open(URL(fileURLWithPath: project.directory))
            },
            .divider,
            .init(tr("新建独立工作树对话"), symbol: "arrow.triangle.branch",
                  disabled: store.creatingWorktree != nil) { confirmWorktree = true },
            .init(project.trusted ? tr("撤销文件夹信任") : tr("信任此文件夹"),
                  symbol: project.trusted ? "xmark.shield" : "checkmark.shield") { confirmTrust = true },
            .divider,
            .init("归档项目", symbol: "archivebox", action: archive),
            .init("解除目录关联…", symbol: "link.badge.minus") { confirmDetach = true },
            .init("删除项目记录…", symbol: "trash", destructive: true) { confirmRemoval = true }
        ]
    }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(.caption2)
                    Image(systemName: project.trusted ? "checkmark.shield.fill" : "folder")
                        .foregroundStyle(project.trusted ? palette.accent : palette.muted)
                    Text(project.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(project.directory + (project.trusted ? tr(" · 已信任") : tr(" · 未信任")))
            if store.creatingWorktree == project.id { ProgressView().controlSize(.small) }
            InkMenu { projectActions } label: {
                Image(systemName: "ellipsis").frame(width: 22, height: 28)
            }.buttonStyle(.plain)
                .accessibilityLabel(tr("项目选项")).help(tr("项目选项"))
            IconControl(symbol: "plus", title: tr("在「%@」中新建对话", String(project.name)), size: 24) {
                navigate(.projectChat(project.id))
            }
        }.foregroundStyle(palette.ink).padding(.leading, 8).padding(.trailing, 4)
            .frame(height: 34).navigationHighlight()
            .inkContextMenu { projectActions }
            .inkSheet(isPresented: $preferences) {
                ProjectPreferences(store: store, project: project)
            }
            .inkSheet(isPresented: $confirmWorktree) {
                ActionDialog(title: tr("新建独立工作树对话"), symbol: "arrow.triangle.branch",
                             confirm: tr("创建工作树"), action: {
                    confirmWorktree = false
                    Task { await store.createWorktree(project) }
                }) {
                    Text(verbatim: project.directory).font(.inkCode(12)).textSelection(.enabled)
                    Text(tr("从 HEAD 新建分支与独立目录，不复制未提交的改动。沿用项目信任，检查点单独开启。删除对话后保留分支和文件。"))
                }
            }
            .inkSheet(isPresented: $confirmTrust) {
                ActionDialog(title: project.trusted ? tr("撤销文件夹信任") : tr("信任此文件夹"),
                             symbol: project.trusted ? "shield.slash" : "checkmark.shield",
                             confirm: project.trusted ? tr("撤销信任") : tr("信任文件夹"),
                             destructive: project.trusted, action: {
                    confirmTrust = false
                    store.trustProject(project.id, trusted: !project.trusted)
                }) {
                    Text(verbatim: project.directory).textSelection(.enabled).font(.inkCode(12)).foregroundStyle(palette.muted)
                    Text(project.trusted
                         ? tr("将停止项目中正在运行的 AI 任务。后续文件操作和开发命令按各对话策略审核。")
                         : tr("从下一轮起，项目内所有对话可直接读写普通文件。测试、构建和格式化等任务可在沙箱内自动运行并修改项目文件。"))
                }
            }
            .inkSheet(isPresented: $confirmDetach) {
                ActionDialog(title: "解除目录关联", symbol: "folder", confirm: "解除关联",
                             enabled: !unsaved && store.creatingWorktree != project.id, action: {
                    confirmDetach = false
                    store.detachProject(project.id)
                }) {
                    Text(verbatim: project.directory)
                    Text("保留对话与本地文件，撤销目录信任。所有关联对话将转为独立对话并切换到纯聊天。项目偏好不再生效。")
                    if unsaved { Text("请先保存或放弃项目内未保存的文件与规则。").foregroundStyle(palette.warning) }
                }
            }
            .inkSheet(isPresented: $confirmRemoval) {
                let running = store.library.chats.contains { $0.project == project.id && store.running($0.id) }
                ActionDialog(title: tr("移除项目"), symbol: "folder.badge.minus", confirm: tr("移除并删除对话"),
                             destructive: true, enabled: !running && !unsaved && store.creatingWorktree != project.id, action: {
                    confirmRemoval = false
                    store.removeProject(project.id)
                }) {
                    Text(verbatim: project.name).font(.inkTitle(14))
                    Text("涉及 \(store.library.chats.filter { $0.project == project.id }.count) 个对话。只想从侧栏隐藏，可改用归档项目。")
                    Text(tr("将永久删除此项目的所有对话、附件、未保存的草稿、检查点、变化记录和项目模板，并撤销信任。"))
                    Text(tr("本地文件、Git 工作树和独立对话会保留。"))
                    if unsaved { Text("请先保存或放弃项目内未保存的文件与规则。").foregroundStyle(palette.warning) }
                    if running { Text(tr("请先停止该项目中运行的对话。")).foregroundStyle(palette.warning) }
                }
            }
    }
}
