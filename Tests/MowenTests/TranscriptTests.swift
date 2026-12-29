// SPDX-License-Identifier: MPL-2.0
@testable import ChatCore
import SwiftUI
import XCTest
@testable import Mowen

final class TranscriptTests: XCTestCase {
    @MainActor
    func testSwitchIgnoresLateVisibilityChangesFromPreviousChat() {
        let a = UUID(), b = UUID()
        var selected = a
        var following = true
        let state = Binding(get: { following }, set: { following = $0 })
        let first = state.transcriptFollow(for: a) { selected }
        let second = state.transcriptFollow(for: b) { selected }
        first.wrappedValue = false
        XCTAssertFalse(following)
        selected = b
        second.wrappedValue = true
        first.wrappedValue = false
        XCTAssertTrue(following)
        second.wrappedValue = false
        first.wrappedValue = true
        XCTAssertFalse(following)
        second.wrappedValue = true
        XCTAssertTrue(following)
    }

    @MainActor
    func testToolTimeUsesMillisecondsForShortCalls() {
        let english = LanguageSettings.shared.resolved == .english
        XCTAssertEqual(ToolSummary.elapsed(0), english ? "Under 1 ms" : "不足 1 毫秒")
        XCTAssertEqual(ToolSummary.elapsed(4), english ? "4 ms" : "4 毫秒")
        XCTAssertEqual(ToolSummary.elapsed(999), english ? "999 ms" : "999 毫秒")
        XCTAssertEqual(ToolSummary.elapsed(1000), english ? "1.0 s" : "1.0 秒")
        XCTAssertEqual(ToolSummary.elapsed(5311), english ? "5.3 s" : "5.3 秒")
    }
}

extension TranscriptTests {
    func testTableFitsShortColumnsWithoutCrushingWideTables() {
        let layout = MarkdownTableLayout(columns: 3, columnLimit: 216, viewport: 326, readableWidth: 140)
        XCTAssertEqual(layout.fittedWidths([104, 216, 56]), [104, 166, 56])
        XCTAssertEqual(layout.fittedWidths([75, 60, 56]), [75, 60, 56])
        XCTAssertEqual(layout.fittedWidths([216, 216, 216]), [216, 216, 216])
        XCTAssertEqual(layout.fittedWidths([200, 200, 46]), [140, 140, 46])
    }

    @MainActor
    func testTableRowsGrowAtTheirActualColumnWidth() {
        for compact in [false, true] {
            let width: CGFloat = compact ? 238 : 620
            let bounds = CGSize(width: width, height: 4_000)
            let header = "| Name | Details | Count |\n| --- | --- | ---: |\n"
            let short = "| A | OK | 1 |\n"
            let long = "| B | **" + String(repeating: "自动换行的长文本", count: 8) + "** | 2 |\n"
            let code = "| C | `" + String(repeating: "veryLongIdentifier", count: 5) + "` | 3 |\n"
            func view(_ rows: String, size: Int = 15) -> MessageMarkdown {
                MessageMarkdown(text: header + rows, compact: compact, fontSize: size, streaming: true)
            }
            let host = NSHostingController(rootView: view(short + short))
            let baseline = host.sizeThatFits(in: bounds).height
            host.rootView = view(long + short)
            let wrapped = host.sizeThatFits(in: bounds)
            XCTAssertLessThanOrEqual(wrapped.width, width)
            XCTAssertGreaterThan(wrapped.height, baseline + 15)
            host.rootView = view(long + code)
            let both = host.sizeThatFits(in: bounds).height
            XCTAssertGreaterThan(both, wrapped.height + 15)
            host.rootView = view(long + code, size: 24)
            XCTAssertGreaterThan(host.sizeThatFits(in: bounds).height, both)
            host.rootView = view(short + short)
            XCTAssertEqual(host.sizeThatFits(in: bounds).height, baseline, accuracy: 1)
        }
    }

    @MainActor
    func testLongParagraphWrapsAndWideBlocksScrollInMini() {
        func size(_ source: String) -> CGSize {
            let view = MessageMarkdown(text: source, compact: true)
            return NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 238, height: 2_000))
        }
        let long = String(repeating: "示例内容", count: 15)
        XCTAssertGreaterThan(size("**正文** " + long).height, size("**正文**").height * 2)
        for source in ["```swift\n" + long, "A|B|C\n---|---|---\n" + long + "|" + long + "|" + long] {
            XCTAssertLessThanOrEqual(size(source).width, 238)
            XCTAssertGreaterThan(size(source).height, 40)
        }
    }

    @MainActor
    func testMarkdownFitsBothMessageWidthsAndAppearances() throws {
        let source = """
        ## 构建结果
        **全部测试通过**。用 `SwiftUI` 原生渲染 [Markdown](https://commonmark.org)。

        > 长代码和宽表格可横向滚动。

        - [x] 校验签名
        - [ ] 发布更新
          1. 运行脚本
          2. 确认安装

        | 模块 | 状态 | 耗时 |
        |:---|:---:|---:|
        | **界面** | 通过 | 0.1s |
        | 核心 | 通过 | 1.2s |

        ```swift
        let title = "墨问"
        print(title)
        ```
        """
        for compact in [false, true] {
            let width: CGFloat = compact ? 300 : 600
            for scheme: ColorScheme in [.light, .dark] {
                let palette = Palette(scheme, accent: .clay, glass: false)
                let content = VStack(spacing: 18) {
                    ForEach([Message.Role.user, .assistant], id: \.rawValue) { role in
                        let text = role == .user ? "用 **Markdown** 整理构建结果，附上 `Swift` 示例。" : source
                        let message = Message(id: UUID(), role: role, text: text, images: [], interrupted: false, model: nil)
                        MessageRow(message: message, palette: palette, streaming: false,
                                   compact: compact, failure: nil, retry: nil, fork: {}, suggest: { _ in })
                    }
                }
                    .frame(width: width, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(palette.ink).padding(16)
                    .background(palette.canvas)
                    .environment(\.colorScheme, scheme).environment(\.inkPalette, palette)
                let host = NSHostingView(rootView: content)
                let size = host.fittingSize
                XCTAssertLessThanOrEqual(size.width, width + 32)
                XCTAssertGreaterThan(size.height, 280)
                XCTAssertLessThan(size.height, 820)
                host.frame.size = size
                host.layoutSubtreeIfNeeded()
                if let directory = ProcessInfo.processInfo.environment["MOWEN_MARKDOWN_PREVIEW"] {
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("preview-\(compact)-\(scheme).png"))
                }
            }
        }
    }
}

extension TranscriptTests {
    func testMessagePointSizesAndFallback() {
        XCTAssertEqual(MessageFontSize.points(0, compact: false), 15)
        XCTAssertEqual(MessageFontSize.points(0, compact: true), 14)
        for compact in [false, true] {
            for value in 12...24 {
                XCTAssertEqual(MessageFontSize.points(value, compact: compact), CGFloat(value))
            }
            for invalid in [-1, 11, 25, Int.max] {
                XCTAssertEqual(MessageFontSize.points(invalid, compact: compact), compact ? 14 : 15)
            }
        }
    }

    @MainActor
    func testSizeUpdatesBothMessageRolesAndMarkdownWithoutChangingContent() {
        let text = "消息预览 · Message preview"
        for compact in [false, true] {
            let width: CGFloat = compact ? 290 : 580
            for role in [Message.Role.user, .assistant] {
                let message = Message(id: UUID(), role: role, text: text, images: [], interrupted: false, model: nil)
                let palette = Palette(.light, accent: .clay, glass: false)
                func row(_ size: Int) -> some View {
                    MessageRow(message: message, palette: palette, streaming: role == .assistant, compact: compact,
                               failure: nil, retry: nil, fork: {}, suggest: { _ in }, fontSize: size)
                        .frame(width: width).fixedSize(horizontal: false, vertical: true)
                }
                let host = NSHostingView(rootView: row(12))
                let small = host.fittingSize
                host.rootView = row(24)
                host.layoutSubtreeIfNeeded()
                XCTAssertGreaterThan(host.fittingSize.height, small.height)
                XCTAssertLessThanOrEqual(host.fittingSize.width, width)
            }
            for source in ["## 标题", "- 1. 正文", "> 引用", "`inline`", "```swift\nprint(123)\n```",
                           "| 标题 | 列 |\n| --- | --- |\n| 内容 | 内容 |"] {
                func measure(_ size: Int) -> CGSize {
                    let view = MessageMarkdown(text: source, compact: compact, fontSize: size)
                    return NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 2000))
                }
                let large = measure(24)
                XCTAssertGreaterThan(large.height, measure(12).height, source)
                XCTAssertLessThanOrEqual(large.width, width, source)
            }
        }
    }

    @MainActor
    private func findSettingsScrollView(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = findSettingsScrollView(child) { return scroll }
        }
        return nil
    }

    @MainActor
    private func checkSettingsScroll(_ view: NSView) throws {
        let scroll = try XCTUnwrap(findSettingsScrollView(view))
        let document = try XCTUnwrap(scroll.documentView)
        let bottom = document.bounds.height - scroll.contentView.bounds.height
        XCTAssertGreaterThan(bottom, 0)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
        XCTAssertEqual(scroll.contentView.bounds.minY, bottom, accuracy: 1)
    }

    @MainActor
    func testMessageFontSettingFitsBothWindows() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(24, forKey: MessageFontSize.key)
        for compact in [false, true] {
            let scheme: ColorScheme = compact ? .dark : .light
            let palette = Palette(scheme, accent: .clay, glass: false)
            let panel = AppearanceSettings(compact: compact, reduceTransparency: true, models: {}, pi: {}, updates: {})
                .environment(\.colorScheme, scheme).environment(\.inkPalette, palette)
                .foregroundStyle(palette.ink).defaultAppStorage(defaults)
            let host = NSHostingView(rootView: panel)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            try await Task.sleep(for: .milliseconds(100))
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize.width, compact ? 326 : 480, accuracy: 1)
            XCTAssertLessThanOrEqual(host.fittingSize.height, compact ? 390 : 520)
            try checkSettingsScroll(host)
            if let path = ProcessInfo.processInfo.environment["MOWEN_FONT_PREVIEW"] {
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("font-\(compact).png"))
            }
        }
    }
}

extension TranscriptTests {
    @MainActor
    func testOpenTranscriptReflowsWhenTheStoredSizeChanges() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(12, forKey: MessageFontSize.key)
        var chat = Conversation()
        let text = String(repeating: "一段既有消息，调整字号时应重新换行。", count: 26)
        chat.messages = [Message(id: UUID(), role: .assistant, text: text, images: [], interrupted: false, model: nil)]
        let view = Transcript(chat: chat, running: false,
                              palette: Palette(.light, accent: .clay, glass: false), compact: false,
                              failure: nil, retry: {}, fork: { _ in }, suggest: { _ in }, seed: { _ in },
                              addImage: {}, following: .constant(false), resizeFollowID: UUID())
            .frame(width: 440, height: 230)
            .defaultAppStorage(defaults)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func height(_ view: NSView) -> CGFloat {
            if let scroll = view as? NSScrollView { return scroll.documentView?.frame.height ?? 0 }
            return view.subviews.map(height).max() ?? 0
        }
        try await Task.sleep(for: .milliseconds(140))
        host.layoutSubtreeIfNeeded()
        let small = height(host)
        XCTAssertGreaterThan(small, 230)
        defaults.set(24, forKey: MessageFontSize.key)
        let deadline = ContinuousClock.now + .seconds(2)
        while height(host) <= small && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
            host.layoutSubtreeIfNeeded()
        }
        XCTAssertGreaterThan(height(host), small)
        XCTAssertEqual(UserDefaults(suiteName: suite)?.integer(forKey: MessageFontSize.key), 24)
    }
}

extension TranscriptTests {
    func testStreamReusesOnlyMatchingCompletedBlocksAndFinalizesFences() {
        let first = MarkdownSnapshot("One\n\n# Two", previous: nil, streaming: true)
        XCTAssertFalse(first.stable.isEmpty)
        let text = "One\n\n# Two\n\n```swift\n\n# inside\n```"
        let second = MarkdownSnapshot(text, previous: first, streaming: true)
        XCTAssertEqual(second.blocks, ReplyBlock.parse(text))
        let replaced = MarkdownSnapshot("Other", previous: second, streaming: true)
        XCTAssertEqual(replaced.blocks, ReplyBlock.parse("Other"))
        XCTAssertEqual(MarkdownSnapshot(text, previous: second, streaming: false).blocks, ReplyBlock.parse(text))
    }
}

extension TranscriptTests {
    func testCommandDetailsAndLegacySteps() throws {
        let old = try JSONDecoder().decode(ToolStep.self, from: Data(#"{"name":"bash","ms":7,"failed":false}"#.utf8))
        XCTAssertNil(old.command)
        XCTAssertNil(old.blocked)
        let cmd = "cd app && grep -n hello file | head -5"
        let activity = try JSONDecoder().decode(Response.self, from: Data(
            #"{"tools":{"chat":{"name":"bash","command":"\#(cmd)","id":"a","output":"first\nsecond","reviewing":false}}}"#.utf8))
        XCTAssertEqual(activity.tools?["chat"]?.command, cmd)
        XCTAssertEqual(activity.tools?["chat"]?.output, "first\nsecond")
        let blocked = try JSONDecoder().decode(ToolStep.self, from: Data(
            #"{"name":"bash","command":"pwd","ms":1,"failed":true,"blocked":true}"#.utf8))
        XCTAssertEqual(blocked.command, "pwd")
        XCTAssertEqual(blocked.blocked, true)
    }

    @MainActor
    func testCollapsedToolSummaryShowsOnlyCountAndTotalSeconds() {
        let first = ToolStep(name: "bash", approval: "项目沙箱", ms: 300, failed: false, command: "node test")
        let last = ToolStep(name: "bash", approval: "手动批准", ms: 1700, failed: true, command: "npm run build")
        let english = LanguageSettings.shared.resolved == .english
        let short = 0.3.formatted()
        XCTAssertEqual(ToolSummary(steps: [first]).summaryTitle,
                       english ? "1 step · \(short) s total" : "1 个步骤 · 共 \(short) 秒")
        for compact in [true, false] {
            let summary = ToolSummary(steps: [first, last], compact: compact)
            XCTAssertEqual(summary.summaryTitle, english ? "2 steps · 2 s total" : "2 个步骤 · 共 2 秒")
            let noCommands = [first, last].map { step in
                var copy = step
                copy.command = nil
                return copy
            }
            let plain = ToolSummary(steps: noCommands, compact: compact)
            let proposal = CGSize(width: compact ? 288 : 640, height: 600)
            XCTAssertEqual(NSHostingController(rootView: summary).sizeThatFits(in: proposal).height,
                           NSHostingController(rootView: plain).sizeThatFits(in: proposal).height, accuracy: 0.5)
        }
    }

    @MainActor
    func testCommandPanelsHandleLongPipelinesAndHiddenArguments() {
        let command = "cd 'project files' && grep -En 'error|warning' Build.log | head -5\n" + String(repeating: "a", count: 1800)
        XCTAssertEqual(ToolSummary.commandText(command), command)
        XCTAssertEqual(ToolSummary.commandText("[REDACTED]"), tr("已隐藏可能包含凭据的命令"))
        for compact in [true, false] {
            let width: CGFloat = compact ? 288 : 640
            let step = ToolStep(name: "bash", approval: "项目沙箱", ms: 300, failed: false, command: command)
            let activity = ToolActivity(name: "bash", id: "first", command: command, output: "line 1\nline 2", reviewing: false)
            let live = NSHostingController(rootView: ToolProgress(tool: activity, compact: compact))
            let summary = NSHostingController(rootView: ToolSummary(steps: [step], compact: compact))
            let proposal = CGSize(width: width, height: 600)
            for size in [live.sizeThatFits(in: proposal), summary.sizeThatFits(in: proposal)] {
                XCTAssertLessThanOrEqual(size.width, width + 1)
                XCTAssertLessThan(size.height, 96)
            }
        }
    }
}
