import SwiftUI
import ChatCore

struct ProjectSetup: View {
    let store: ChatStore
    @State private var folder: URL?
    @State private var trusted = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inkPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PanelHeader(title: "新建项目", compact: false) {
                IconControl(symbol: "xmark", title: "关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Button(action: chooseFolder) {
                HStack(spacing: 12) {
                    Image(systemName: "folder").font(.title2).foregroundStyle(palette.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(folder?.lastPathComponent ?? "选择本地文件夹").font(.headline)
                        Text(folder?.path ?? "项目中的对话将使用同一个工作目录")
                            .font(.callout).foregroundStyle(palette.muted).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(palette.muted)
                }.padding(14).inkSurface().contentShape(Rectangle())
            }.buttonStyle(.plain).help(folder?.path ?? "选择本地文件夹")
            VStack(alignment: .leading, spacing: 6) {
                Toggle("信任此文件夹", isOn: $trusted).disabled(folder == nil)
                Text("项目中的所有对话都可直接读写、编辑和检索普通文件，仍遵守只读和禁用工具设置。")
                    .padding(.leading, 20).font(.callout).foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            InkRule()
            Label("默认由 AI 替你批准低风险操作，可能产生额外用量。删除、越界和外发仍会询问。", systemImage: "checkmark.shield")
                .font(.callout).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("创建并新建对话") {
                    guard let folder else { return }
                    if store.addProject(folder, trusted: trusted) { dismiss() }
                    else { error = store.storageError }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(folder == nil)
            }
        }.padding(22).frame(width: 432).background(palette.canvas)
    }

    private func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.allowsMultipleSelection = false
        picker.prompt = "选择文件夹"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        folder = url.resolvingSymlinksInPath()
        trusted = false
        error = nil
    }
}

struct ProjectHeading: View {
    let project: LocalProject
    let store: ChatStore
    let collapsed: Bool
    let toggle: () -> Void
    @Environment(\.inkPalette) private var palette
    @State private var confirmTrust = false
    @State private var confirmRemoval = false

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
            }.buttonStyle(.plain).help(project.directory + (project.trusted ? " · 已信任" : " · 未信任"))
            Menu {
                Button("在访达中打开") { NSWorkspace.shared.open(URL(fileURLWithPath: project.directory)) }
                Button(project.trusted ? "撤销文件夹信任…" : "信任此文件夹…") { confirmTrust = true }
                Divider()
                Button("移除项目…") { confirmRemoval = true }
            } label: {
                Image(systemName: "ellipsis").frame(width: 22, height: 28)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22)
                .accessibilityLabel("项目选项").help("项目选项")
            IconControl(symbol: "plus", title: "在「\(project.name)」中新建对话", size: 24) {
                store.projectChat(project.id)
            }
        }.foregroundStyle(palette.ink).padding(.leading, 8).padding(.trailing, 4)
            .frame(height: 34).navigationHighlight()
            .alert(project.trusted ? "撤销文件夹信任？" : "信任此文件夹？", isPresented: $confirmTrust) {
                Button("取消", role: .cancel) {}
                Button(project.trusted ? "撤销信任" : "信任文件夹") { store.trustProject(project.id, trusted: !project.trusted) }
            } message: {
                Text(project.directory + "\n" + (project.trusted
                    ? "将停止项目中正在运行的 AI 任务，后续文件操作按各对话策略审核。"
                    : "此项目的所有对话都可直接读写、编辑和检索普通文件。从下一轮开始生效。"))
            }
            .alert("移除项目「\(project.name)」？", isPresented: $confirmRemoval) {
                Button("取消", role: .cancel) {}
                Button("移除项目", role: .destructive) { store.removeProject(project.id) }
            } message: { Text("撤销文件夹信任，保留本地文件、对话及各自的工作目录。") }
    }
}
