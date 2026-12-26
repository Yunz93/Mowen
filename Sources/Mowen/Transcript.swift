import SwiftUI
import ChatCore

extension Binding where Value == Bool {
    // The outgoing lazy stack may report its end disappearing after the new chat appears.
    func transcriptFollow(for id: UUID, selected: @escaping () -> UUID) -> Binding<Bool> {
        Binding(get: { wrappedValue }, set: { value in
            guard selected() == id else { return }
            wrappedValue = value
        })
    }
}

struct Transcript: View {
    let chat: Conversation
    let running: Bool
    let approvalID: UUID?
    let palette: Palette
    let compact: Bool
    let failure: String?
    let retry: () -> Void
    let fork: (UUID) -> Void
    let suggest: (String) -> Void
    let seed: (String) -> Void
    let addImage: () -> Void
    @Binding var following: Bool
    let resizeFollowID: UUID

    var body: some View {
        if chat.messages.isEmpty {
            if compact {
                Text(tr("想聊点什么？")).font(.system(size: 16, weight: .medium)).foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                welcome
            }
        } else {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(chat.messages) { message in
                            let last = chat.messages.last?.id == message.id
                            MessageRow(message: message, palette: palette, streaming: last && running,
                                       compact: compact, failure: last ? failure : nil,
                                       retry: last && !running ? retry : nil,
                                       fork: { fork(message.id) }, suggest: suggest)
                                .padding(.top, message.role == .user ? (compact ? 22 : 26) : (compact ? 12 : 14))
                        }
                        Color.clear.frame(height: compact ? 14 : 20).id("end")
                            .onAppear { following = true }
                            .onDisappear { following = false }
                    }
                    .frame(maxWidth: compact ? .infinity : ChatLayout.column)
                    .padding(.leading, compact ? MiniLayout.inset : ChatLayout.gutter)
                    .padding(.trailing, compact ? 2 : ChatLayout.gutter)
                    .frame(maxWidth: .infinity)
                }
                .onAppear { following = true; reader.scrollTo("end", anchor: .bottom) }
                .onChange(of: chat.messages.last?.id) { following = true; reader.scrollTo("end", anchor: .bottom) }
                // The approval panel reduces the viewport, and actions appear only after streaming.
                .onChange(of: approvalID) {
                    if following { reader.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: running) {
                    if !running && following { reader.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: resizeFollowID) {
                    reader.scrollTo("end", anchor: .bottom)
                }
                .onChange(of: chat.messages.last?.steps?.count) {
                    if following { reader.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: chat.messages.last?.text) {
                    if following { reader.scrollTo("end", anchor: .bottom) }
                }
                .overlay(alignment: .bottom) {
                    if !following {
                        IconControl(symbol: "arrow.down", title: tr("回到最新消息")) {
                            reader.scrollTo("end", anchor: .bottom)
                        }.floatingSurface(18).padding(8)
                    }
                }
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            InkMark(size: 56)
            Text(tr("从哪里开始？")).font(.inkTitle(28))
            HStack(spacing: 9) {
                Suggestion(title: tr("添加附件"), symbol: "paperclip", action: addImage)
                Suggestion(title: tr("引用文件"), symbol: "at") { seed("@") }
                Suggestion(title: QuickPrompt.review.title, symbol: "arrow.triangle.branch") {
                    seed(QuickPrompt.review.body)
                }
            }.padding(.top, 4)
        }.frame(maxWidth: .infinity)
    }
}

private struct Suggestion: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @Environment(\.inkPalette) private var palette
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 13))
                .foregroundStyle(hovered ? palette.accent : palette.muted)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .inkRow(selected: hovered).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }
    }
}

private struct MessageRow: View {
    let message: Message
    let palette: Palette
    let streaming: Bool
    let compact: Bool
    let failure: String?
    let retry: (() -> Void)?
    let fork: () -> Void
    let suggest: (String) -> Void
    @State private var copied = false
    @State private var hovered = false
    @FocusState private var menuFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var user: Bool { message.role == .user }
    private var controls: ReplyControls {
        .presentation(compact: compact, streaming: streaming, interrupted: message.interrupted, canRetry: retry != nil)
    }

    var body: some View {
        VStack(alignment: user ? .trailing : .leading, spacing: compact ? 6 : 10) {
            if user {
                if !message.images.isEmpty && message.files?.isEmpty == false {
                    // Keep mixed attachments together when space allows.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            fileLabels.fixedSize()
                            photos(width: compact ? 58 : 96)
                        }
                        VStack(alignment: .trailing, spacing: 6) {
                            fileLabels
                            photos(width: compact ? 58 : 96)
                        }
                    }
                } else {
                    fileLabels
                    if !message.images.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            photos(width: compact ? 90 : 145)
                            photos(width: compact ? 64 : 94)
                            photos(width: 58)
                        }
                    }
                }
                if !message.text.isEmpty {
                    Text(verbatim: message.text)
                        .font(.system(size: compact ? 14 : 15)).lineSpacing(compact ? 4 : 6)
                        .textSelection(.enabled)
                        .padding(.vertical, compact ? 8 : 10).padding(.horizontal, compact ? 12 : 15)
                        .background(palette.bubble, in: UnevenRoundedRectangle(
                            topLeadingRadius: compact ? 15 : 18, bottomLeadingRadius: compact ? 15 : 18,
                            bottomTrailingRadius: compact ? 7 : 5, topTrailingRadius: compact ? 15 : 18))
                        .contextMenu { Button(tr("复制消息"), action: copyText) }
                }
            } else {
                if let steps = message.steps, !steps.isEmpty {
                    ToolSummary(steps: steps)
                }
                if !message.text.isEmpty {
                    Answer(text: message.text, compact: compact)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, controls == .hoverMenu || controls == .retryLink ? MiniLayout.menuWidth : 0)
                        .overlay(alignment: .topTrailing) {
                            if controls == .hoverMenu || controls == .retryLink { replyMenu }
                        }
                        .contentShape(Rectangle())
                } else if streaming {
                    ProgressView().controlSize(.small)
                }
                if !streaming && (message.interrupted || failure != nil) {
                    HStack {
                        Text(tr(failure ?? "生成已停止")).font(.callout).foregroundStyle(palette.muted)
                        if controls == .retryLink, let retry {
                            Button(tr("重试"), action: retry).buttonStyle(.link)
                        }
                    }
                }
                if controls == .toolbar {
                    actions.focused($menuFocused)
                        .opacity(hovered || menuFocused || copied || message.interrupted ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovered)
                }
            }
        }
        .padding(.leading, user ? (compact ? 38 : 44) : 0)
        .padding(.trailing, user && compact ? MiniLayout.inset - 2 : 0)
        .frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
        .onHover { hovered = $0 }
    }

    private var fileLabels: some View {
        ForEach(Array((message.files ?? []).enumerated()), id: \.offset) { _, file in
            Label(file.name, systemImage: "doc.text").font(.callout).lineLimit(1)
                .truncationMode(compact ? .middle : .tail)
                .padding(9).background(palette.bubble, in: RoundedRectangle(cornerRadius: 10))
                .help(file.name)
        }
    }

    private var replyMenu: some View {
        Menu {
            Button(tr("复制回复"), action: copyText)
            if !message.interrupted { Button(tr("从这里创建分支"), action: fork) }
            if let retry { Button(tr("重新生成"), action: retry) }
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(palette.muted)
                .frame(width: MiniLayout.menuWidth, height: 18).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: MiniLayout.menuWidth)
        .accessibilityLabel(tr("回复操作"))
        .focused($menuFocused)
        .opacity(hovered || menuFocused ? 1 : 0)
    }

    private func photos(width: CGFloat) -> some View {
        HStack(spacing: compact ? 5 : 7) {
            ForEach(message.images.indices, id: \.self) { i in
                Thumbnail(data: message.images[i], size: width, ratio: compact ? 1.28 : 1.17)
            }
        }.fixedSize()
    }

    private var actions: some View {
        HStack(spacing: 3) {
            if !message.text.isEmpty {
                IconControl(symbol: copied ? "checkmark" : "doc.on.doc", title: tr("复制回复"),
                            size: 28, action: copyText)
                    .task(id: copied) {
                        if copied { try? await Task.sleep(for: .seconds(1)); copied = false }
                    }
            }
            if let retry {
                IconControl(symbol: "arrow.clockwise", title: tr("重新生成"), size: 28, action: retry)
            }
            if !message.interrupted {
                Menu {
                    Button(tr("从这里创建分支"), action: fork)
                    Divider()
                    Button(tr("再短一点")) { suggest(tr("再短一点")) }
                    Button(tr("换个更轻松的语气")) { suggest(tr("换个更轻松的语气")) }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 28)
                .accessibilityLabel(tr("更多回复操作"))
            }
        }
        .foregroundStyle(palette.muted).tint(palette.muted).padding(.leading, -6)
    }

    private func copyText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message.text, forType: .string)
        copied = true
    }
}

private struct Answer: View {
    let text: String
    let compact: Bool
    @Environment(\.inkPalette) private var palette

    var body: some View {
        let blocks = ReplyBlock.parse(text, splitParagraphs: true)
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .body(let body):
                    inline(body).font(.system(size: compact ? 14 : 15)).lineSpacing(compact ? 4 : 6)
                case .heading(let heading):
                    inline(heading).font(.inkTitle(compact ? 16 : 19))
                case .code(let code):
                    ScrollView(.horizontal) {
                        Text(verbatim: code).font(.inkCode(compact ? 12 : 13)).lineSpacing(4).padding(12)
                    }.frame(maxWidth: .infinity, alignment: .leading).inkSurface()
                }
            }
        }
    }

    private func inline(_ string: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let formatted = try? AttributedString(markdown: string, options: options) { return Text(formatted) }
        return Text(verbatim: string)
    }
}
