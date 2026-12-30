// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class ReplyTimelineTests: XCTestCase {
    private func step(_ position: Int? = nil) -> ToolStep {
        ToolStep(name: "read", approval: nil, ms: 310, failed: false, textOffset: position)
    }

    private func reply(_ text: String, _ steps: [ToolStep]) -> Message {
        Message(id: UUID(), role: .assistant, text: text, images: [], steps: steps,
                interrupted: false, model: nil)
    }

    func testSeparateBatchesDuringStreamingAndExport() {
        let first = "先查看目录 🔍", second = "再核对文件。", last = "**完成**"
        let a = step(first.utf8.count), b = step((first + second).utf8.count)
        var message = reply(first, [a, a])
        XCTAssertEqual(message.replyParts(), [.text(first), .tools([a, a])])
        message.text += second
        message.steps?.append(b)
        message.text += last
        XCTAssertEqual(message.replyParts(), [.text(first), .tools([a, a]), .text(second), .tools([b]), .text(last)])
        let separated = [first, second, last].joined(separator: "\n\n")
        XCTAssertEqual(message.readableText(), separated)
        var chat = Conversation()
        chat.messages = [Message(id: UUID(), role: .user, text: "检查", images: [], interrupted: false, model: nil), message]
        let export = ConversationExport(chat)
        XCTAssertEqual(export.turns.first?.1, separated)
        XCTAssertTrue(export.document(.html).contains(separated))
        XCTAssertEqual(message.text, first + second + last)
    }

    func testLegacyOrInvalidPositionsPreserveTextAndEveryStep() {
        for steps in [[step()], [step(-1)], [step(1)], [step(8)], [step(6), step(3)], [step(3), step()]] {
            XCTAssertEqual(reply("中文", steps).replyParts(), [.tools(steps), .text("中文")])
        }
        XCTAssertEqual(reply("中文", [step(0)]).replyParts(), [.tools([step(0)]), .text("中文")])
        XCTAssertEqual(reply("", [step(0)]).replyParts(), [.tools([step(0)])])
        XCTAssertEqual(reply("中文", []).replyParts(), [.text("中文")])
    }

    func testRecoveryOnlyUsesMatchingCheckpointAndVisibleContent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let message = reply("开始结束", [step()])
        var chat = Conversation()
        chat.messages = [message]
        let id = chat.id.uuidString.lowercased()
        let dir = root.appendingPathComponent("Agent/sessions/" + id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let rows = """
        {"type":"session","id":"\(id)"}
        {"type":"message","id":"1","parentId":null,"message":{"role":"assistant","content":[{"type":"thinking","text":"hidden"},{"type":"text","text":"开始"}]}}
        {"type":"message","id":"2","parentId":"1","message":{"role":"toolResult","toolName":"read","content":[{"type":"text","text":"secret"}]}}
        {"type":"message","id":"3","parentId":"1","message":{"role":"assistant","content":[{"type":"text","text":"other"}]}}
        {"type":"message","id":"4","parentId":"2","message":{"role":"assistant","content":[{"type":"text","text":"结束"}]}}
        {"type":"custom","id":"5","parentId":"4","customType":"mowen.completed","data":"\(message.id.uuidString)"}
        """
        try rows.write(to: dir.appendingPathComponent("turn_\(id).jsonl"), atomically: true, encoding: .utf8)
        let source = LocalPi(root: root)
        let positions = try await source.replyOffsets(for: chat)
        XCTAssertEqual(positions[message.id], [6])
        XCTAssertEqual(message.replyParts(recovered: positions[message.id]), [.text("开始"), .tools([step()]), .text("结束")])
        chat.messages[0].text += "!"
        let mismatch = try await source.replyOffsets(for: chat)
        XCTAssertTrue(mismatch.isEmpty)
    }

    @MainActor
    func testWaitingForReplyKeepsProgressOnSummaryLine() {
        let steps = Array(repeating: step(0), count: 21)
        for compact in [false, true] {
            let size = CGSize(width: compact ? 292 : 506, height: 500)
            let palette = Palette(.light, accent: .clay, glass: false)
            func height(_ steps: [ToolStep]) -> CGFloat {
                let row = MessageRow(message: reply("", steps), palette: palette, streaming: true,
                                     compact: compact, failure: nil, retry: nil, fork: {}, suggest: { _ in })
                return NSHostingController(rootView: row).sizeThatFits(in: size).height
            }
            let summary = ToolSummary(steps: steps, compact: compact)
            let lineHeight = NSHostingController(rootView: summary).sizeThatFits(in: size).height
            XCTAssertGreaterThan(height([]), 0)
            XCTAssertEqual(height(steps), lineHeight + (compact ? 4 : 8), accuracy: 0.5)
        }
    }

    @MainActor
    func testTimelineFitsStandardAndMini() throws {
        let first = "我先看一下项目结构和现有配置。"
        let next = "找到了两处需要同步的设置。我会分别修改，再运行测试。"
        let last = "两处设置已同步，测试通过。"
        let a = step(first.utf8.count), b = step((first + next).utf8.count)
        let message = reply(first + next + last, [a, a, a, b, b])
        for compact in [false, true] {
            let width: CGFloat = compact ? 292 : 506
            let scheme: ColorScheme = compact ? .dark : .light
            let palette = Palette(scheme, accent: .clay, glass: false)
            let view = MessageRow(message: message, palette: palette, streaming: false, compact: compact,
                                  failure: nil, retry: nil, fork: {}, suggest: { _ in })
                .frame(width: width).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(palette.ink).padding(18).background(palette.canvas)
                .environment(\.inkPalette, palette).environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(host.fittingSize.width, width + 36)
            XCTAssertGreaterThan(host.fittingSize.height, 150)
            if let path = ProcessInfo.processInfo.environment["MOWEN_REPLY_PREVIEW"] {
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("reply-\(compact).png"))
            }
        }
    }
}
