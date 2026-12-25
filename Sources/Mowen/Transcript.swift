import SwiftUI
import ChatCore

struct Transcript: View {
    let chat: Conversation
    let running: Bool
    let palette: Palette
    let compact: Bool
    let failure: String?
    let retry: () -> Void
    let suggest: (String) -> Void
    let seed: (String) -> Void
    let addImage: () -> Void
    @State private var following = true

    var body: some View {
        if chat.messages.isEmpty {
            welcome
        } else {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: compact ? 16 : 28) {
                        ForEach(chat.messages) { message in
                            let last = chat.messages.last?.id == message.id
                            MessageRow(message: message, palette: palette, streaming: last && running,
                                       compact: compact, failure: last ? failure : nil,
                                       retry: last && !running ? retry : nil,
                                       suggest: suggest)
                        }
                        Color.clear.frame(height: 1).id("end")
                            .onAppear { following = true }
                            .onDisappear { following = false }
                    }
                    .frame(maxWidth: 732)
                    .padding(.horizontal, compact ? 14 : 34)
                    .padding(.top, compact ? 16 : 32)
                    .frame(maxWidth: .infinity)
                }
                .onAppear { reader.scrollTo("end", anchor: .bottom) }
                .onChange(of: chat.messages.last?.id) { following = true; reader.scrollTo("end", anchor: .bottom) }
                .onChange(of: chat.messages.last?.text) {
                    if following { reader.scrollTo("end", anchor: .bottom) }
                }
                .overlay(alignment: .bottom) {
                    if !following {
                        IconControl(symbol: "arrow.down", title: "回到最新消息") {
                            reader.scrollTo("end", anchor: .bottom)
                        }.floatingSurface(18).padding(8)
                    }
                }
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: compact ? 8 : 14) {
            InkMark(size: compact ? 36 : 46)
            Text("想聊点什么？").font(.inkTitle(compact ? 20 : 28))
            if !compact {
                Text("写下一个想法，或从一张照片开始。").foregroundStyle(palette.muted)
                HStack(spacing: 10) {
                    Suggestion(title: "看看照片", action: addImage)
                    Suggestion(title: "写一段话") { seed("帮我写一段适合发给朋友的话，") }
                    Suggestion(title: "规划旅行") { seed("帮我规划一次周末旅行，") }
                }.padding(.top, 6)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct Suggestion: View {
    let title: String
    let action: () -> Void
    @Environment(\.inkPalette) private var palette
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13))
                .foregroundStyle(hovered ? palette.accent : palette.muted)
                .padding(.horizontal, 13).padding(.vertical, 7)
                .background(palette.accent.opacity(hovered ? 0.1 : 0), in: Capsule())
                .overlay(Capsule().strokeBorder(palette.rule))
                .contentShape(Capsule())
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
    let suggest: (String) -> Void
    @State private var copied = false
    private var user: Bool { message.role == .user }

    var body: some View {
        VStack(alignment: user ? .trailing : .leading, spacing: compact ? 6 : 10) {
            if user {
                if !message.images.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        photos(width: compact ? 90 : 145)
                        photos(width: compact ? 64 : 94)
                        photos(width: 58)
                    }
                }
                if !message.text.isEmpty {
                    Text(verbatim: message.text)
                        .font(.system(size: compact ? 13 : 15)).lineSpacing(compact ? 4 : 6)
                        .textSelection(.enabled)
                        .padding(.vertical, compact ? 9 : 12).padding(.horizontal, compact ? 12 : 18)
                        .background(palette.bubble, in: UnevenRoundedRectangle(
                            topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 5, topTrailingRadius: 18))
                        .contextMenu { Button("复制消息", action: copyText) }
                }
            } else {
                HStack(spacing: 8) {
                    InkMark(size: compact ? 19 : 23)
                    Text("墨问").font(.inkTitle(compact ? 16 : 18))
                    if streaming { ProgressView().controlSize(.small) }
                }.help(message.model ?? "墨问")
                if !message.text.isEmpty {
                    Answer(text: message.text, compact: compact).textSelection(.enabled)
                }
                if message.interrupted && !streaming {
                    Text(failure ?? "生成已停止").font(.callout).foregroundStyle(palette.muted)
                }
                if !streaming { actions }
            }
        }
        .padding(.leading, user ? (compact ? 16 : 44) : 0)
        .frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
    }

    private func photos(width: CGFloat) -> some View {
        HStack(spacing: compact ? 5 : 7) {
            ForEach(message.images.indices, id: \.self) { i in
                Thumbnail(data: message.images[i], size: width, ratio: compact ? 1.28 : 1.17)
            }
        }.fixedSize()
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 4) {
            if !message.text.isEmpty {
                IconControl(symbol: copied ? "checkmark" : "doc.on.doc", title: "复制回复",
                            size: 29, action: copyText)
                    .task(id: copied) {
                        if copied { try? await Task.sleep(for: .seconds(1)); copied = false }
                    }
            }
            if let retry {
                IconControl(symbol: "arrow.clockwise", title: "重新生成", size: 29, action: retry)
            }
        }.foregroundStyle(palette.muted).padding(.leading, -6)
        if retry != nil && !compact && !message.interrupted {
            HStack(spacing: 9) {
                Suggestion(title: "再短一点") { suggest("再短一点") }
                Suggestion(title: "换个更轻松的语气") { suggest("换个更轻松的语气") }
            }
        }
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
        let blocks = ReplyBlock.parse(text)
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .body(let body):
                    inline(body).font(.system(size: compact ? 14 : 16)).lineSpacing(compact ? 5 : 8)
                case .heading(let heading):
                    inline(heading).font(.inkTitle(compact ? 18 : 22))
                case .code(let code):
                    ScrollView(.horizontal) {
                        Text(verbatim: code).font(.system(.body, design: .monospaced)).padding(12)
                    }.background(palette.paper, in: RoundedRectangle(cornerRadius: 10))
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
