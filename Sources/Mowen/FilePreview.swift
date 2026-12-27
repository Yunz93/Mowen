// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

@MainActor @Observable
final class FileDraft {
    private(set) var original: WorkspaceTextFile
    var text: String
    var editing = false
    private(set) var saving = false
    private(set) var conflict = false
    private(set) var issue: String?
    var modified: Bool { !text.utf8.elementsEqual(original.text.utf8) }

    init(_ file: WorkspaceTextFile) {
        original = file
        text = file.text
    }

    func refresh(_ latest: WorkspaceTextFile?) {
        guard !saving else { return }
        guard let latest, latest.file == original.file, latest.root == original.root else {
            conflict = true
            return
        }
        if !modified && !editing {
            original = latest
            text = latest.text
        }
        conflict = !original.matches(latest)
    }

    func save() async {
        guard modified, !saving, !conflict else { return }
        saving = true
        issue = nil
        defer { saving = false }
        let snapshot = original, edit = text
        do {
            original = try await Task.detached(priority: .userInitiated) { try snapshot.saving(edit) }.value
            // Saving can normalize pasted CRLFs. Keep any edits made during I/O.
            if text.utf8.elementsEqual(edit.utf8), modified { text = original.text }
        } catch { issue = error.localizedDescription }
    }
}

struct FilePreview: View {
    let root: URL
    let file: URL
    let refresh: UUID
    @Bindable var navigation: FileNavigation
    @Environment(\.inkPalette) private var palette
    @State private var media = false
    @State private var error: String?
    @State private var discard = false
    @State private var reload = UUID()

    private var draft: FileDraft? { navigation.drafts[file] }

    var body: some View {
        Group {
            if let draft {
                document(draft)
            } else if let error {
                Text(error).padding()
            } else if media {
                QuickLookFile(file: file).id(refresh)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: [refresh, reload]) { await load() }
        .inkConfirmation(tr("放弃未保存的修改？"), isPresented: $discard, symbol: "arrow.counterclockwise",
                         confirm: tr("放弃修改"), destructive: true, detail: file.lastPathComponent,
                         message: tr("将重新读取磁盘上的文件，当前草稿会被丢弃。")) {
            navigation.drafts[file] = nil
            reload = UUID()
        }
    }

    private func load() async {
        let format = FileRendering(file)
        let before = draft?.original
        error = nil
        do {
            let latest = try await Task.detached(priority: .userInitiated) { [file, root] in
                if format == .quickLook {
                    try WorkspaceFiles.validate(file, root: root)
                    return nil as WorkspaceTextFile?
                }
                return try WorkspaceTextFile(file: file, root: root)
            }.value
            guard !Task.isCancelled, file == navigation.selection else { return }
            if let draft {
                if let before, draft.original.matches(before) { draft.refresh(latest) }
            } else if let latest {
                navigation.drafts[file] = FileDraft(latest)
            } else { media = true }
        } catch {
            guard !Task.isCancelled else { return }
            if let draft, draft.modified || draft.editing {
                draft.refresh(nil)
            } else {
                navigation.drafts[file] = nil
                self.error = error.localizedDescription
            }
        }
    }

    private func document(_ draft: FileDraft) -> some View {
        @Bindable var draft = draft
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                InkChoice(title: tr("显示方式"), selection: $draft.editing, options: [false, true],
                          segmented: true, compact: true) { tr($0 ? "编辑" : "预览") }.fixedSize()
                Spacer(minLength: 0)
                if draft.saving {
                    ProgressView().controlSize(.small)
                } else if draft.modified {
                    Circle().fill(palette.accent).frame(width: 7, height: 7).help(tr("未保存"))
                    IconControl(symbol: "arrow.uturn.backward", title: tr("放弃修改"), size: 24) { discard = true }
                }
                Button(tr("保存")) { Task { await draft.save() } }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!draft.modified || draft.saving || draft.conflict)
            }.inspectorBar()
            InkRule()
            if draft.conflict || draft.issue != nil {
                HStack {
                    Text(draft.conflict ? tr("磁盘文件已变动，当前内容已保留。") : (draft.issue ?? ""))
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(tr("重新载入")) {
                        if draft.modified { discard = true }
                        else { navigation.drafts[file] = nil; reload = UUID() }
                    }.controlSize(.small)
                }.padding(10)
            }
            if draft.editing {
                LiteralTextEditor(text: $draft.text).padding(10)
            } else {
                FileContents(format: FileRendering(file), text: draft.text).equatable()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
