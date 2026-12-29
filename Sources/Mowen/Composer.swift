// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import UniformTypeIdentifiers
import ChatCore
import PDFKit

enum ComposerIntent: Equatable {
    case send, queue, choose(Int), wait

    static func submit(running: Bool, explicit: Bool, loading: Bool, count: Int, index: Int) -> Self {
        if !explicit {
            if loading { return .wait }
            if (0..<count).contains(index) { return .choose(index) }
        }
        return running ? .queue : .send
    }
}

struct Composer: View {
    @Binding var draft: Draft
    @Binding var importing: Bool
    var typing: FocusState<Bool>.Binding
    let compact: Bool
    let condensed: Bool
    let fastAvailable: Bool
    var connected = true
    let project: LocalProject?
    let mode: ToolMode
    let setMode: (ToolMode) -> Void
    let references: [Conversation]
    let policy: ApprovalPolicy
    let setPolicy: (ApprovalPolicy) -> Void
    let running: Bool
    let palette: Palette
    let showConfiguration: () -> Void
    let send: () -> Void
    let stop: () -> Void
    let chat: Conversation
    let runtime: PiRuntime
    let prompts: PromptLibrary
    let command: (String) -> Void
    let append: (Bool) -> Void
    let canSteer: Bool
    var pasteboard: () -> NSPasteboard = { .general }
    @State private var showingApproval = false
    @State private var shortPolicy = false
    @State private var managingTemplates = false
    @State private var choices: [QuickAction] = []
    @State private var skillRevision = UUID()
    @State private var matched = ""
    @State private var cursor = ChoiceCursor()
    @State private var dismissedToken: String?
    @State private var loadingChoices = false
    private var token: String? { condensed ? nil : QuickPrompt.token(in: draft.text) }
    private var suggestions: [QuickAction] { matched == token && token != dismissedToken ? choices : [] }
    private var supplemental: Bool { canSteer && draft.images.isEmpty && draft.files.isEmpty }
    @State private var error: String?
    @State private var targeted = false

    private var empty: Bool {
        draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.images.isEmpty && draft.files.isEmpty
    }

    private var choiceRequest: String? {
        guard let token else { return nil }
        return "\(chat.mode.rawValue):\(token):\(prompts.revision):\(skillRevision)"
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            if !draft.files.isEmpty || !draft.images.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { attachments }.padding(.horizontal, 4)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red).lineLimit(condensed ? 1 : 3).help(error) }
            if !suggestions.isEmpty && typing.wrappedValue {
                QuickChoices(actions: suggestions, compact: compact, cursor: $cursor, select: choose)
            }
            let controls = HStack(spacing: compact ? 6 : 10) {
                if !compact { attachmentMenu }
                if compact {
                    modelButton
                    policyButton(iconOnly: true)
                } else {
                    // Measure the available row once, not two complete button
                    // trees on every focus or enabled-state change.
                    HStack(spacing: 6) {
                        modelButton
                        policyButton(iconOnly: shortPolicy)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: Bool.self) { $0.size.width < 320 } action: { shortPolicy = $0 }
                }
                if running && !empty {
                    if supplemental {
                        Button {
                            guard !ChoiceCursor.composing else { return }
                            append(true)
                        } label: {
                            if compact {
                                Image(systemName: "arrow.turn.up.right").frame(width: 22, height: 28)
                            } else {
                                Label(tr("引导"), systemImage: "arrow.turn.up.right")
                                    .font(.system(size: 13, weight: .medium))
                                    .padding(.horizontal, 9).frame(height: 28)
                                    .background(palette.accent.opacity(0.10), in: Capsule())
                            }
                        }
                        .fixedSize().foregroundStyle(palette.accent)
                        .accessibilityLabel(tr("引导本轮")).help(tr("引导本轮（⌥⌘↩）"))
                        .keyboardShortcut(typing.wrappedValue ? KeyboardShortcut(.return, modifiers: [.command, .option]) : nil)
                    }
                    IconControl(symbol: "text.badge.plus", title: tr("排队发送（⌘↩）"), size: compact ? 23 : 28) {
                        guard !ChoiceCursor.composing else { return }
                        append(false)
                    }
                }
                Button(action: running ? stop : send) {
                    Image(systemName: running ? "stop.fill" : "arrow.up")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: compact ? 30 : 34, height: compact ? 30 : 34)
                        .background(empty && !running ? palette.ink.opacity(0.25) : palette.fill, in: Circle())
                }
                .background {
                    if typing.wrappedValue && !empty {
                        Button(running ? tr("排队发送") : tr("发送消息")) {
                            guard !ChoiceCursor.composing else { return }
                            submit(explicit: true)
                        }.keyboardShortcut(.return, modifiers: .command)
                            .frame(width: 0, height: 0).clipped().accessibilityHidden(true)
                    }
                }
                .disabled(!running && empty)
                .accessibilityLabel(running ? tr("停止生成") : tr("发送消息"))
                .help(running ? tr("停止生成") : tr("发送（⌘ ↩）"))
            }.buttonStyle(.plain).font(.system(size: 15)).tint(palette.muted)
            // AnyLayout keeps the same field editor and selection in both window modes.
            let layout = compact ? AnyLayout(HStackLayout(spacing: 6))
                                 : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            layout {
                if compact {
                    attachmentMenu.buttonStyle(.plain).font(.system(size: 15)).tint(palette.muted)
                }
                messageField.frame(maxWidth: .infinity)
                controls
            }
        }
        .padding(compact ? 8 : 14)
        .modifier(ComposerSurface(compact: compact, focused: typing.wrappedValue, targeted: targeted))
    }

    var body: some View {
        editor
        .inkSheet(isPresented: $showingApproval) {
            ApprovalSettings(compact: compact, chat: chat, project: project, policy: policy,
                             setMode: setMode, setPolicy: setPolicy)
                .disabled(running)
        }
        .inkSheet(isPresented: $managingTemplates) {
            VStack(spacing: 12) {
                PanelHeader(title: tr("提示词模板"), symbol: "text.quote", compact: compact) {
                    IconControl(symbol: "xmark", title: tr("关闭")) { managingTemplates = false }
                        .keyboardShortcut(.cancelAction)
                }
                PromptTemplates(library: prompts, compact: compact) { text in
                    managingTemplates = false
                    insertTemplate(text)
                }
            }
            .padding(InkLayout.panelInset(compact))
            .frame(width: compact ? ChatLayout.compactWidth : 450, height: compact ? 340 : 484)
        }
        .onReceive(NotificationCenter.default.publisher(for: .agentSkillsChanged)) { _ in
            if token?.first == "@" { skillRevision = UUID() }
        }
        .task(id: choiceRequest) {
            choices = []
            cursor = ChoiceCursor()
            dismissedToken = nil
            loadingChoices = token != nil
            guard let token else { return }
            do {
                if token.first == "@" { try await Task.sleep(for: .milliseconds(110)) }
                let results = try await QuickAction.find(token, chat: chat, runtime: runtime, templates: prompts.templates)
                guard !Task.isCancelled else { return }
                loadingChoices = false
                choices = results
                matched = token
            } catch { if !Task.isCancelled { loadingChoices = false; self.error = error.localizedDescription } }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .text, .pdf, .json, .sourceCode] + ["md","doc","docx"].compactMap { UTType(filenameExtension: $0) }, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): addFiles(urls)
            case .failure(let failure):
                if (failure as NSError).code != NSUserCancelledError { error = tr("无法打开附件。") }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, urls.allSatisfy({ $0.isFileURL }) else { return false }
            addFiles(urls)
            return true
        } isTargeted: { targeted = $0 }
    }

    @ViewBuilder private var attachments: some View {
        ForEach(draft.files.indices, id: \.self) { index in
            HStack {
                Label(draft.files[index].name, systemImage: "doc.text").lineLimit(1)
                    .truncationMode(compact ? .middle : .tail).help(draft.files[index].name)
                Button { draft.files.remove(at: index); error = nil } label: {
                    Image(systemName: "xmark.circle")
                }.buttonStyle(.plain).accessibilityLabel(tr("移除文件"))
            }.font(.callout)
            .frame(maxWidth: compact ? 154 : 220)
            .padding(.horizontal, compact ? 8 : 0)
            .padding(.vertical, condensed ? 2 : compact ? 6 : 0)
            .background(compact ? palette.bubble : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        }
        if !draft.images.isEmpty {
            HStack {
                ForEach(draft.images.indices, id: \.self) { index in
                    Thumbnail(data: draft.images[index], size: condensed ? 22 : compact ? 38 : 62)
                        .overlay(alignment: .topTrailing) {
                            Button {
                                draft.images.remove(at: index)
                                error = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.7))
                            }.buttonStyle(.plain).help(tr("移除图片")).accessibilityLabel(tr("移除图片"))
                        }
                }
            }
        }
    }

    private var messageField: some View {
        TextField(tr("发消息"), text: $draft.text,
                  prompt: Text(running ? tr("输入后引导或排队…") : (compact ? tr("发消息…") : tr("输入消息，@ 引用文件，/ 使用指令"))).foregroundColor(palette.muted), axis: .vertical)
            .font(.system(size: compact ? 14 : 15)).textFieldStyle(.plain).lineLimit(condensed ? 1...1 : compact ? 1...4 : 2...8)
            .padding(.horizontal, compact ? 0 : 5)
            .focused(typing)
            .background {
                if typing.wrappedValue { ComposerPaste(paste: paste) }
            }
            .onKeyPress(keys: [.upArrow, .downArrow, .escape]) { key in
                guard typing.wrappedValue, key.modifiers.intersection([.command,.option,.control,.shift]).isEmpty,
                      !ChoiceCursor.composing, token != nil, dismissedToken == nil else { return .ignored }
                if key.key == .escape {
                    dismissedToken = token
                    return .handled
                }
                return cursor.move(key.key, count: suggestions.count) ? .handled : .ignored
            }
            .onSubmit { if !empty && !ChoiceCursor.composing { submit() } }
    }

    private func paste(into editor: NSTextView, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard typing.wrappedValue else { return false }
        let board = pasteboard()
        if board.availableType(from: [.fileURL]) != nil,
           let urls = board.readObjects(forClasses: [NSURL.self],
                                        options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            addFiles(urls)
        } else if board.availableType(from: [.string]) != nil {
            // Leave Command-V to AppKit when the clipboard includes plain text.
            guard modifiers == .control, let text = board.string(forType: .string) else { return false }
            editor.breakUndoCoalescing()
            editor.insertText(text, replacementRange: editor.selectedRange())
            editor.breakUndoCoalescing()
        } else if let image = NSImage(pasteboard: board) {
            add(image)
        } else {
            return false
        }
        return true
    }

    private func submit(explicit: Bool = false) {
        let waiting = token != nil && dismissedToken == nil && loadingChoices
        switch ComposerIntent.submit(running: running, explicit: explicit, loading: waiting,
                                     count: suggestions.count, index: cursor.index) {
        case .send: send()
        case .queue: append(false)
        case .choose(let index): choose(suggestions[index])
        case .wait: break
        }
    }

    private func choose(_ item: QuickAction) {
        guard let token, matched == token else { return }
        do {
            var text = String(draft.text.dropLast(token.count))
            switch item {
            case .file, .skill:
                guard draft.files.count < 4 else { throw SetupError("每条消息最多添加 4 个文档。") }
                if case let .file(file, root) = item {
                    draft.files.append(try WorkspaceFiles.reference(file, root: root))
                } else if case let .skill(skill) = item {
                    guard chat.mode != .chat else { return }
                    draft.files.append(try runtime.skillReference(skill, project: chat.project))
                    text += tr("请使用附件中的技能，")
                }
            case let .prompt(template): text += template.body
            case let .command(name, _):
                if name == "compact" && (running || !chat.hasCompletedReply) {
                    throw SetupError("请在有完整回复且生成结束后压缩。")
                }
                command(name)
            }
            choices = []
            draft.text = text
            error = nil
            if case .command = item { return }
            typing.wrappedValue = true
        } catch { self.error = error.localizedDescription }
    }

    private func insertTemplate(_ text: String) {
        draft.text += (draft.text.isEmpty ? "" : "\n\n") + text
        typing.wrappedValue = true
    }

    private func templateSection(_ title: String, _ templates: [QuickPrompt]) -> [InkMenuItem] {
        guard !templates.isEmpty else { return [] }
        return [.note(title)] + templates.map { item in
            InkMenuItem(item.title, symbol: "text.alignleft") { insertTemplate(item.body) }
        }
    }

    private func attachmentItems() -> [InkMenuItem] {
        var items: [InkMenuItem] = [
            .shortcut(tr("选择图片或文档…"), symbol: "photo.on.rectangle", short: tr("图片或文档")) { importing = true },
            .shortcut(tr("粘贴图片"), symbol: "doc.on.clipboard") {
                add(NSPasteboard.general.readObjects(forClasses: [NSImage.self])?.first as? NSImage)
            },
            .divider,
            .init(tr("引用文件或技能"), symbol: "at") {
                draft.text += draft.text.isEmpty ? "@" : " @"
                typing.wrappedValue = true
            },
            .submenu(tr("提示词模板"), symbol: "text.badge.star") {
                templateSection(tr("当前项目"), prompts.local)
                    + templateSection(tr("所有对话"), prompts.personal)
                    + templateSection(tr("内置"), prompts.builtIns)
                    + [.divider, .init(tr("管理模板…"), symbol: "slider.horizontal.3") { managingTemplates = true }]
            }
        ]
        if !references.isEmpty {
            items.append(.submenu(tr("引用其他对话"), symbol: "bubble.left.and.bubble.right") {
                references.map { item in
                    InkMenuItem(item.title, symbol: "bubble.left") {
                        do {
                            guard draft.files.count < 4 else { throw SetupError("每条消息最多添加 4 个文档。") }
                            draft.files.append(try item.reference())
                            error = nil
                            typing.wrappedValue = true
                        } catch { self.error = tr("无法引用，请检查附件数量或对话内容。") }
                    }
                }
            })
        }
        return items
    }

    private var attachmentMenu: some View {
        InkMenu(compact: compact, width: compact ? 268 : 312, items: attachmentItems) {
            Image(systemName: "plus").font(.system(size: 15))
                .frame(width: 32, height: 32).contentShape(Circle())
                .background(palette.ink.opacity(compact ? 0 : 0.045), in: Circle())
        }
        .buttonStyle(.plain).frame(width: 34)
        .tint(palette.muted)
        .accessibilityLabel(tr("添加附件"))
        .help(tr("最多 4 张图片和 4 个文档，文档按正文发送"))
    }

    private var modelButton: some View {
        let fast = connected && fastAvailable && chat.fast
        let level = connected && chat.service.levels.count > 1 ? (chat.thinking ?? .off).label : nil
        let name = connected ? chat.service.displayName : tr("选择模型")
        let summary = [name, level, fast ? "Fast" : nil]
            .compactMap { $0 }.joined(separator: " · ")
        return Button(action: showConfiguration) {
            HStack(spacing: 6) {
                if compact {
                    Image(systemName: fast ? "bolt.fill" : "slider.horizontal.3")
                        .font(.system(size: 14)).foregroundStyle(fast ? palette.accent : palette.muted)
                } else {
                    Text(name).fontWeight(.medium).foregroundStyle(palette.ink)
                        .lineLimit(1).truncationMode(.middle)
                    if let level {
                        Text("·").fixedSize()
                        Text(level).fixedSize()
                    }
                    if fast {
                        HStack(spacing: 3) {
                            Image(systemName: "bolt.fill").font(.caption)
                            Text("Fast")
                        }.foregroundStyle(palette.accent).fixedSize()
                    }
                    ChoiceChevron()
                }
            }.font(.system(size: 13)).foregroundStyle(palette.muted)
                .frame(minWidth: 24, minHeight: 28).contentShape(Rectangle())
        }.buttonStyle(ChoiceButtonStyle(compact: compact, subtle: compact)).disabled(running)
            .help(tr("模型配置 · ") + summary)
            .accessibilityLabel(tr("模型配置")).accessibilityValue(summary)
    }

    private func policyButton(iconOnly: Bool) -> some View {
        Button { showingApproval = true } label: {
            HStack(spacing: 4) {
                Image(systemName: policy.symbol)
                if !iconOnly {
                    Text(mode == .standard || mode == .full || policy == .disabled ? policy.label : mode.label)
                    ChoiceChevron()
                }
            }.font(.system(size: 13)).foregroundStyle(policy == .unrestricted ? palette.warning : palette.muted)
                .frame(minWidth: 24, minHeight: 28).contentShape(Rectangle())
        }.buttonStyle(ChoiceButtonStyle(compact: compact, subtle: iconOnly)).fixedSize()
            .disabled(running).help(mode.label + " · " + policy.label)
            .accessibilityLabel(tr("工具审批")).accessibilityValue(mode.label + " · " + policy.label)
    }

    private func addFiles(_ urls: [URL]) {
        error = nil
        for url in urls {

            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey])
                guard info.isRegularFile == true, (info.fileSize ?? .max) <= 20 * 1024 * 1024 else {
                    throw SetupError("请选择不超过 20 MB 的文件。")
                }
                if info.contentType?.conforms(to: .image) == true {
                    add(NSImage(contentsOf: url))
                } else {
                    guard draft.files.count < 4 else { throw SetupError("每条消息最多添加 4 个文档。") }
                    let text: String
                    switch url.pathExtension.lowercased() {
                    case "pdf": text = PDFDocument(url: url)?.string ?? ""
                    case "doc", "docx":
                        let kind: NSAttributedString.DocumentType = url.pathExtension.lowercased() == "doc" ? .docFormat : .officeOpenXML
                        text = try NSAttributedString(url: url, options: [.documentType: kind], documentAttributes: nil).string
                    default:
                        text = try String(contentsOf: url, encoding: .utf8)
                        guard !text.contains("\0") else { throw SetupError("无法读取此文档，请选择文本文件。") }
                    }
                    draft.files.append(try Attachment(name: url.lastPathComponent, text: text))
                }
            } catch { self.error = (error as? SetupError)?.errorDescription ?? tr("无法读取附件，请检查文件格式。") }
            if error != nil { break }
        }
        typing.wrappedValue = true
    }

    private func add(_ image: NSImage?) {
        guard draft.images.count < 4 else { error = tr("每条消息最多添加 4 张图片。"); return }
        guard let image, image.size.width > 0, image.size.height > 0 else {
            error = tr("未找到可用的图片。")
            return
        }
        let scale = min(1, 2048 / max(image.size.width, image.size.height))
        let size = NSSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
        let resized = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            NSBezierPath(rect: rect).fill()
            image.draw(in: rect)
            return true
        }
        guard let tiff = resized.tiffRepresentation,
              let data = NSBitmapImageRep(data: tiff)?.representation(using: .jpeg, properties: [.compressionFactor: 0.82]),
              data.count <= 5 * 1024 * 1024 else {
            error = tr("无法转换图片或图片超过 5 MB。")
            return
        }
        draft.images.append(data)
        error = nil
    }
}

private struct ComposerSurface: ViewModifier {
    let compact: Bool
    let focused: Bool
    let targeted: Bool
    @Environment(\.inkPalette) private var palette

    func body(content: Content) -> some View {
        let border = RoundedRectangle(cornerRadius: 18, style: .continuous)
        content
            .background {
                if palette.glass {
                    GlassPlate(radius: 18, raised: !compact)
                } else {
                    border.fill(palette.paper)
                        .shadow(color: .black.opacity(palette.dark ? 0.16 : 0.055),
                                radius: compact ? 4 : 12, y: compact ? 1 : 4)
                }
            }
            .overlay {
                let ring = palette.glass && focused ? palette.accent.opacity(0.38) : palette.ink.opacity(focused ? 0.18 : 0.10)
                border.strokeBorder(targeted ? palette.accent : ring, lineWidth: targeted ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }
}

struct Thumbnail: View {
    let data: Data
    let size: CGFloat
    var ratio: CGFloat = 1
    @State private var preview = false
    var body: some View {
        if let image = NSImage(data: data) {
            Button { preview = true } label: {
                Image(nsImage: image).resizable().scaledToFill().frame(width: size, height: size / ratio)
                    .clipShape(RoundedRectangle(cornerRadius: size > 90 ? 14 : 9))
            }.buttonStyle(.plain).help(tr("查看图片"))
                .popover(isPresented: $preview) {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: 520, height: 420)
                        .windowSurface(.sheet)
                }
        }
    }
}
