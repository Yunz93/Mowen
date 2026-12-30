// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

extension Binding where Value == Bool {
    // Ignore pending geometry updates from the outgoing conversation.
    func transcriptFollow(for id: UUID, selected: @escaping () -> UUID) -> Binding<Bool> {
        Binding(get: { wrappedValue }, set: { value in
            guard selected() == id else { return }
            wrappedValue = value
        })
    }
}

private struct HistoryDestinationKey: EnvironmentKey {
    static let defaultValue: HistoryHit.Location? = nil
}
extension EnvironmentValues {
    var historyDestination: HistoryHit.Location? {
        get { self[HistoryDestinationKey.self] }
        set { self[HistoryDestinationKey.self] = newValue }
    }
}

struct Transcript: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.historyDestination) private var destination
    @State private var pageEnd: Int?
    @State private var marked: UUID?
    private var end: Int { min(pageEnd ?? chat.messages.count, chat.messages.count) }
    private var start: Int { max(0, end - pageSize) }
    let chat: Conversation
    let running: Bool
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
    var recoveredOffsets: [UUID: [Int]] = [:]
    @State private var pageSize = 60
    @State private var tracking = ScrollTracking()
    @State private var actions = TranscriptActions()
    @AppStorage(MessageFontSize.key) private var fontSize = MessageFontSize.automatic

    var body: some View {
        if chat.messages.isEmpty {
            if compact {
                Text(tr("想聊点什么？")).font(.system(size: 16, weight: .medium)).foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                welcome
            }
        } else {
            // Keep callbacks current even when the message itself hasn't changed.
            let _ = actions.update(retry: retry, fork: fork, suggest: suggest)
            ScrollViewReader { reader in
                ScrollView {
                    // A lazy stack can move the end offscreen as tall replies replace its estimates.
                    // Measure the loaded page so the scroll target and text share the same layout.
                    VStack(alignment: .leading, spacing: 0) {
                        if start > 0 {
                            Button(tr("加载更早消息")) {
                                let anchor = chat.messages[start].id
                                pageSize = 120
                                pageEnd = min(chat.messages.count, start + 60)
                                following = false
                                DispatchQueue.main.async { reader.scrollTo(anchor, anchor: .top) }
                            }.buttonStyle(.link)
                        }
                        ForEach(chat.messages[start..<end]) { message in
                            let last = chat.messages.last?.id == message.id
                            TranscriptEntry(message: message, palette: palette, compact: compact,
                                            fontSize: fontSize, recoveredOffsets: recoveredOffsets[message.id],
                                            streaming: last && running, failure: last ? failure : nil,
                                            canRetry: last && !running, actions: actions)
                                .equatable()
                                .background(marked == message.id ? palette.accent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 10))
                                .transition(.asymmetric(insertion: .opacity, removal: .identity))
                                .id(message.id)
                                .padding(.top, message.role == .user ? (compact ? 22 : 26) : (compact ? 12 : 14))
                        }
                        if end < chat.messages.count {
                            Button("加载较新消息") {
                                let anchor = chat.messages[end-1].id
                                pageEnd = end + 60 >= chat.messages.count ? nil : end + 60
                                DispatchQueue.main.async { reader.scrollTo(anchor, anchor: .bottom) }
                            }.buttonStyle(.link)
                        }
                        Color.clear.frame(height: compact ? 14 : 20).id("end")
                    }
                    .animation(reduceMotion || !following ? nil : .easeOut(duration: 0.14), value: chat.messages.last?.id)
                    .frame(maxWidth: compact ? .infinity : ChatLayout.column)
                    .padding(.leading, compact ? MiniLayout.inset : ChatLayout.gutter)
                    .padding(.trailing, compact ? 2 : ChatLayout.gutter)
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: TranscriptPosition?.self) { proxy in
                        guard let viewport = proxy.bounds(of: .scrollView) else { return nil }
                        return TranscriptPosition(height: proxy.size.height, viewport: viewport)
                    } action: { position in
                        guard let position else { return }
                        let previous = tracking.previous
                        tracking.previous = position
                        // Reflow (including asynchronous Markdown) is not a user scroll.
                        if position.atEnd && pageEnd == nil && marked == nil {
                            if !following { following = true }
                        } else if previous?.height != position.height || previous?.viewport.size != position.viewport.size {
                            if following { reader.scrollTo("end", anchor: .bottom) }
                        } else if following, let previous, position.viewport.minY < previous.viewport.minY {
                            following = false
                        }
                    }
                }
                .onChange(of: chat.messages.last?.id, initial: true) { before, _ in
                    guard before != nil || destination == nil else { return }
                    if before != nil && !following { return }
                    pageEnd = nil
                    marked = nil
                    following = true
                    reader.scrollTo("end", anchor: .bottom)
                }
                .task(id: destination) {
                    guard case let .message(id) = destination, let index = chat.messages.firstIndex(where: { $0.id == id }) else { return }
                    following = false
                    marked = id
                    pageSize = 60
                    pageEnd = index + 30 < chat.messages.count ? index + 30 : nil
                    await Task.yield()
                    if !Task.isCancelled { reader.scrollTo(id, anchor: .center) }
                }
                .onChange(of: resizeFollowID) {
                    if following { reader.scrollTo("end", anchor: .bottom) }
                }
                .overlay(alignment: .bottom) {
                    if !following {
                        IconControl(symbol: "arrow.down", title: tr("回到最新消息")) {
                            pageEnd = nil
                            marked = nil
                            following = true
                            DispatchQueue.main.async { reader.scrollTo("end", anchor: .bottom) }
                        }.floatingSurface(18).padding(8)
                    }
                }
            }
        }
    }

    // Coordinates are bookkeeping for the next event, not presentation state.
    private final class ScrollTracking {
        var previous: TranscriptPosition?
    }

    private struct TranscriptPosition: Equatable {
        let height: CGFloat
        let viewport: CGRect
        var atEnd: Bool { height - viewport.maxY <= 1 }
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

final class TranscriptActions: Equatable {
    static func == (lhs: TranscriptActions, rhs: TranscriptActions) -> Bool { lhs === rhs }

    private(set) var retry: () -> Void = {}
    private(set) var fork: (UUID) -> Void = { _ in }
    private(set) var suggest: (String) -> Void = { _ in }

    func update(retry: @escaping () -> Void, fork: @escaping (UUID) -> Void, suggest: @escaping (String) -> Void) {
        self.retry = retry
        self.fork = fork
        self.suggest = suggest
    }
}

// Only the tail normally changes on a stream update. Include all visual inputs
// so edits, recovered step positions and transitions to history still reflow.
struct TranscriptEntry: View, Equatable {
    let message: Message
    let palette: Palette
    let compact: Bool
    let fontSize: Int
    let recoveredOffsets: [Int]?
    let streaming: Bool
    let failure: String?
    let canRetry: Bool
    let actions: TranscriptActions

    var body: some View {
        MessageRow(message: message, palette: palette, streaming: streaming, compact: compact,
                   failure: failure, retry: canRetry ? { actions.retry() } : nil,
                   fork: { actions.fork(message.id) }, suggest: { actions.suggest($0) },
                   fontSize: fontSize, recoveredOffsets: recoveredOffsets)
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

struct MessageRow: View {
    let message: Message
    let palette: Palette
    let streaming: Bool
    let compact: Bool
    let failure: String?
    let retry: (() -> Void)?
    let fork: () -> Void
    let suggest: (String) -> Void
    var fontSize = MessageFontSize.automatic
    var recoveredOffsets: [Int]? = nil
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
                    MessageMarkdown(text: message.text, compact: compact, fontSize: fontSize, streaming: streaming).equatable()
                        .padding(.vertical, compact ? 8 : 10).padding(.horizontal, compact ? 12 : 15)
                        .background(palette.bubble, in: UnevenRoundedRectangle(
                            topLeadingRadius: compact ? 15 : 18, bottomLeadingRadius: compact ? 15 : 18,
                            bottomTrailingRadius: compact ? 7 : 5, topTrailingRadius: compact ? 15 : 18))
                        .inkContextMenu { [.init(tr("复制消息"), symbol: "doc.on.doc", action: copyText)] }
                }
            } else {
                if let name = message.botName {
                    Text(verbatim: name).font(.caption.weight(.semibold)).foregroundStyle(palette.muted)
                        .help(message.model ?? name)
                }
                replyContent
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
        // Crossing gaps between tool groups shouldn't toggle the row toolbar.
        .contentShape(Rectangle())
        .onHover { if !user { hovered = $0 } }
    }

    @ViewBuilder private var replyContent: some View {
        let parts = message.replyParts(recovered: recoveredOffsets)
        let lastText = parts.lastIndex { if case .text = $0 { return true }; return false }
        if streaming && parts.isEmpty {
            ProgressView().controlSize(.small)
        }
        ForEach(parts.indices, id: \.self) { i in
            switch parts[i] {
            case .tools(let steps):
                ToolSummary(steps: steps, compact: compact, waitingForReply: streaming && lastText == nil)
                    .padding(.vertical, compact ? 2 : 4)
            case .text(let text):
                let hasMenu = i == lastText && (controls == .hoverMenu || controls == .retryLink)
                MessageMarkdown(text: text, compact: compact, fontSize: fontSize,
                                streaming: streaming && i == parts.count - 1, inTranscript: true).equatable()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, hasMenu ? MiniLayout.menuSize + 2 : 0)
                    .frame(minHeight: hasMenu ? MiniLayout.menuSize : nil, alignment: .topLeading)
                    .overlay(alignment: .topTrailing) {
                        if hasMenu { replyMenu }
                    }
                    .contentShape(Rectangle())
            }
        }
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
        InkMenu(compact: true) {
            var items: [InkMenuItem] = [.shortcut(tr("复制回复"), symbol: "doc.on.doc", action: copyText)]
            if !message.interrupted {
                items.append(.shortcut(tr("从这里创建分支"), symbol: "arrow.triangle.branch", short: tr("创建分支"), action: fork))
            }
            if let retry { items.append(.shortcut(tr("重新生成"), symbol: "arrow.clockwise", action: retry)) }
            return items
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(palette.muted)
                .opacity(hovered || menuFocused ? 1 : 0)
                .frame(width: MiniLayout.menuSize, height: MiniLayout.menuSize).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("回复操作"))
        .focused($menuFocused)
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
                InkMenu {
                    [
                        .init(tr("从这里创建分支"), symbol: "arrow.triangle.branch", action: fork),
                        .divider,
                        .init(tr("再短一点"), symbol: "text.alignleft") { suggest(tr("再短一点")) },
                        .init(tr("换个更轻松的语气"), symbol: "face.smiling") { suggest(tr("换个更轻松的语气")) }
                    ]
                } label: {
                    Image(systemName: "ellipsis").frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("更多回复操作"))
            }
        }
        .foregroundStyle(palette.muted).tint(palette.muted).padding(.leading, -6)
    }

    private func copyText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message.readableText(recovered: recoveredOffsets), forType: .string)
        copied = true
    }
}
