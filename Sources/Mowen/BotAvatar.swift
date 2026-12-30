// SPDX-License-Identifier: MPL-2.0
import ChatCore
import ImageIO
import SwiftUI

// The symbol is also stored in past replies. Keep its meaning stable across edits.
enum BotPortrait: String, CaseIterable, Identifiable {
    case glasses = "pencil.tip"
    case headphones = "chevron.left.forwardslash.chevron.right"
    case beret = "paintbrush"
    case star = "sparkles"
    case goggles = "ladybug"
    case scholar = "book"
    case detective = "magnifyingglass"
    case wink = "lightbulb"
    case scarf = "person.2"

    var id: String { rawValue }
    var name: String {
        switch self {
        case .glasses: return "暖橙圆镜"
        case .headphones: return "蓝色耳机"
        case .beret: return "松绿画家"
        case .star: return "紫色星星"
        case .goggles: return "飞行眼镜"
        case .scholar: return "银框学者"
        case .detective: return "格纹侦探"
        case .wink: return "粉发眨眼"
        case .scarf: return "红围巾"
        }
    }

    static func suggested(for bots: [BotProfile]) -> Self {
        let used = Set(bots.map(\.symbol))
        return allCases.first { !used.contains($0.rawValue) } ?? .star
    }

    var image: CGImage? { Self.images[self] }

    // Slice the bundled 3 × 3 sheet once, never on each streamed token.
    private static let images: [Self: CGImage] = {
        guard let url = Brand.botPortraitsURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return [:] }
        let side = CGFloat(sheet.width / 3)
        var result = [Self: CGImage]()
        for (i, portrait) in allCases.enumerated() {
            let tile = CGRect(x: CGFloat(i % 3) * side, y: CGFloat(i / 3) * side, width: side, height: side)
            result[portrait] = sheet.cropping(to: tile.insetBy(dx: 3, dy: 3))
        }
        return result
    }()
}

enum BotStatus: String, CaseIterable {
    case idle = "空闲中", queued = "排队中", thinking = "思考中", busy = "忙碌中"
    case planning = "分工中", reviewing = "等你确认", summarizing = "汇总中", failed = "遇到问题"
    case responding = "回应中", awaitingReply = "等回复", unavailable = "暂停接单"

    var icon: String {
        switch self {
        case .idle: return "checkmark"
        case .queued: return "hourglass"
        case .thinking: return "ellipsis"
        case .busy: return "bolt.fill"
        case .awaitingReply: return "bubble.left"
        case .unavailable: return "pause.fill"
        case .responding: return "arrowshape.turn.up.left.fill"
        case .planning: return "arrow.triangle.branch"
        case .reviewing: return "hand.raised.fill"
        case .summarizing: return "text.alignleft"
        case .failed: return "exclamationmark"
        }
    }

    var tint: Color {
        switch self {
        case .idle: return Color(red: 0.10, green: 0.58, blue: 0.40)
        case .queued, .unavailable: return .gray
        case .awaitingReply: return .indigo
        case .thinking: return .indigo
        case .busy: return Color(red: 0.91, green: 0.43, blue: 0.08)
        case .planning, .summarizing, .responding: return .blue
        case .reviewing: return .purple
        case .failed: return .red
        }
    }
}

extension AgentGroup {
    func status(of bot: UUID) -> BotStatus {
        // A lead may both answer and summarize in the same turn.
        guard let reply = (plan ?? turns.last)?.replies.last(where: { $0.bot.id == bot }) else { return .idle }
        switch reply.state {
        case .queued: return .queued
        case .running:
            if plan != nil { return .planning }
            if reply.summary { return .summarizing }
            if reply.replyTo != nil { return .responding }
            return reply.text.isEmpty ? .thinking : .busy
        case .done: return plan?.tasks.isEmpty == false ? .reviewing : .idle
        case .failed: return .failed
        case .stopped: return .idle
        }
    }
}

struct BotAvatar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let bot: BotProfile
    var size: CGFloat = 36
    var status: BotStatus?
    @Environment(\.inkPalette) private var palette

    var body: some View {
        PortraitImage(portrait: BotPortrait(rawValue: bot.symbol) ?? .star, size: size)
            .overlay(alignment: .bottomTrailing) {
                if let status {
                    let diameter = max(13, size * 0.43)
                    Image(systemName: status.icon)
                        .font(.system(size: diameter * 0.57, weight: .heavy))
                        .foregroundStyle(.white).frame(width: diameter, height: diameter)
                        .background(status.tint, in: Circle())
                        .overlay(Circle().strokeBorder(palette.canvas, lineWidth: 1.5))
                        .offset(x: 2, y: 1)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: status)
                }
            }.accessibilityHidden(true)
    }
}

private struct PortraitImage: View {
    let portrait: BotPortrait
    let size: CGFloat

    var body: some View {
        Group {
            if let image = portrait.image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
            } else {
                Image(systemName: portrait.rawValue).font(.system(size: size * 0.48))
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .overlay(Circle().strokeBorder(.black.opacity(0.07)))
    }
}

struct BotPortraitPicker: View {
    @Binding var symbol: String
    let compact: Bool
    @Environment(\.inkPalette) private var palette

    var body: some View {
        let choice = BotPortrait(rawValue: symbol) ?? .star
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("选择头像").fontWeight(.medium)
                Text(choice.name).foregroundStyle(palette.muted)
            }
            let column = GridItem(.fixed(44), spacing: compact ? 8 : 5)
            LazyVGrid(columns: Array(repeating: column, count: compact ? 5 : 9), alignment: .leading, spacing: 6) {
                ForEach(BotPortrait.allCases) { portrait in
                    let chosen = choice == portrait
                    Button { symbol = portrait.rawValue } label: {
                        PortraitImage(portrait: portrait, size: compact ? 36 : 38)
                            .padding(3)
                            .overlay(Circle().strokeBorder(chosen ? palette.accent : .clear, lineWidth: 2))
                            .overlay(alignment: .bottomTrailing) {
                                if chosen {
                                    Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, palette.fill).background(.white, in: Circle())
                                }
                            }
                    }
                    .buttonStyle(.plain).help(portrait.name).accessibilityLabel(portrait.name)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
    }
}
