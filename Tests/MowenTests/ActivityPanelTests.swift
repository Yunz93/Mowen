// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class ActivityPanelTests: XCTestCase {
    @MainActor
    func testDisclosureTogglesFromLabelAndArrow() async throws {
        var expanded = false
        let binding = Binding(get: { expanded }, set: { expanded = $0 })
        let group = DisclosureGroup(isExpanded: binding) {
            Text("详情")
        } label: {
            Text("模型")
        }
        .disclosureGroupStyle(InkDisclosureStyle())
        .frame(width: 280, height: 120, alignment: .topLeading)
        let host = NSHostingView(rootView: group)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(160))
        for (x, expected) in [(220.0, true), (6.0, false)] {
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: host.bounds.height - 11),
                                               modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                               clickCount: 1, pressure: 1)
                window.sendEvent(try XCTUnwrap(event))
            }
            try await Task.sleep(for: .milliseconds(60))
            XCTAssertEqual(expanded, expected)
        }
    }

    func testUsageReportFollowsScopeAndSelectedChat() {
        let project = UUID()
        func chat(_ tokens: UInt64, in project: UUID) -> Conversation {
            var chat = Conversation()
            chat.project = project
            chat.meter = [ModelUsage(provider: "openai", model: "sample", input: tokens, output: 0,
                                     cache: 0, tokens: tokens, requests: 1, unpriced: 0, cost: 1, currency: "USD")]
            return chat
        }

        var library = Library()
        XCTAssertTrue(UsageScope.all.report(in: library).isEmpty)
        library.chats = [chat(10, in: project), chat(20, in: project), chat(40, in: UUID())]
        library.selected = library.chats[1].id
        XCTAssertEqual(UsageScope.all.report(in: library).map(\.tokens), [70])
        XCTAssertEqual(UsageScope.current.report(in: library).map(\.tokens), [20])
        let rows = UsageScope.project(project).report(in: library)
        XCTAssertEqual(rows.map(\.tokens), [30])
        XCTAssertEqual(rows.first?.cost, 2)
        XCTAssertTrue(UsageScope.project(UUID()).report(in: library).isEmpty)
        library.selected = library.chats[2].id
        XCTAssertEqual(UsageScope.current.report(in: library).map(\.tokens), [40])
    }

    @MainActor
    func testExpandedUsageMetricsFitLongValuesInBothWindows() {
        for compact in [true, false] {
            let width: CGFloat = (compact ? 326 : 480) - 2 * InkLayout.panelInset(compact) - 18
            let proposal = CGSize(width: width, height: 300)
            func measure(_ row: ModelUsage, multiple: Bool) -> CGSize {
                let view = UsageMetrics(row: row, showCurrency: multiple, compact: compact)
                return NSHostingController(rootView: view).sizeThatFits(in: proposal)
            }
            var row = ModelUsage(provider: "openai-codex", model: "example", input: 444083, output: 44502,
                                 cache: 7488571, tokens: 7977156, requests: 64, unpriced: 0,
                                 cost: 16.6563448, currency: "USD")
            let regular = measure(row, multiple: false)
            XCTAssertLessThanOrEqual(regular.width, width + 1)
            XCTAssertLessThan(regular.height, 80)
            row.requests = 123_456_789
            row.input = 1_234_567_890_123
            row.output = row.input
            row.cache = row.input
            row.tokens = row.input * 3
            let wrapped = measure(row, multiple: false)
            XCTAssertLessThanOrEqual(wrapped.width, width + 1)
            if compact { XCTAssertGreaterThan(wrapped.height, regular.height) }
            for code in ["USD", "CNY", nil] {
                row.currency = code
                let billed = measure(row, multiple: true)
                XCTAssertLessThanOrEqual(billed.width, width + 1)
                XCTAssertGreaterThan(billed.height, wrapped.height)
            }
        }
    }

    @MainActor
    func testActivityAndConnectionPanelsFitBothWindows() throws {
        let vendor = PiCatalog.Vendor(id: "openai-codex", name: String(repeating: "Example", count: 15),
                                      oauth: true, apiKey: true, signed: true)
        let recommendation = try XCTUnwrap(ConnectionProvider.list(PiCatalog(providers: [vendor]), saved: []).first)
        for compact in [true, false] {
            let width: CGFloat = compact ? 326 : 480
            let height: CGFloat = compact ? 350 : 480
            let rows = ["USD", "CNY", nil].map { code in
                ModelUsage(provider: "moonshotai-cn", model: String(repeating: "long-model-id", count: 8),
                           input: 900001, output: 100004, cache: 123, tokens: 1000128,
                           requests: 3, unpriced: 1, cost: 1.23456, currency: code)
            }
            let report = NSHostingController(rootView: UsageReport(rows: rows, compact: compact))
            let proposal = CGSize(width: width - 40, height: height - 110)
            XCTAssertLessThanOrEqual(report.sizeThatFits(in: proposal).width, proposal.width + 1)
            var library = Library()
            library.chats[0].meter = rows
            let center = ActivityCenter(library: library, compact: compact, initialScope: .current, close: {})
            let size = NSHostingView(rootView: center).fittingSize
            XCTAssertEqual(size.width, width, accuracy: 1)
            XCTAssertEqual(size.height, height, accuracy: 1)
            let start = ConnectionStart(recommended: recommendation, localDetected: true, compact: compact,
                                        start: {}, other: {}, importPi: {})
            let available = CGSize(width: width - 2 * InkLayout.panelInset(compact), height: height - 80)
            let startSize = NSHostingController(rootView: start).sizeThatFits(in: available)
            XCTAssertLessThanOrEqual(startSize.width, available.width + 1)
            XCTAssertLessThanOrEqual(startSize.height, available.height + 1)
            let editor = ExtensionScopeEditor(name: vendor.name, scope: .init(enabled: true, projects: []),
                                              projects: [], compact: compact, save: { _ in })
            let editorSize = NSHostingView(rootView: editor).fittingSize
            XCTAssertLessThanOrEqual(editorSize.width, width + 1)
            XCTAssertLessThanOrEqual(editorSize.height, height + 1)
        }
    }
}

extension ActivityPanelTests {
    func testWarningAndSelectedTextContrastInBothThemes() {
        for scheme in [ColorScheme.light, .dark] {
            var env = EnvironmentValues()
            env.colorScheme = scheme
            func luminance(_ color: Color) -> Double {
                let c = color.resolve(in: env)
                return 0.2126 * Double(c.linearRed) + 0.7152 * Double(c.linearGreen) + 0.0722 * Double(c.linearBlue)
            }
            for glass in [false, true] {
                let p = Palette(scheme, accent: .clay, glass: glass)
                for (fg, bg) in [(p.ink, p.selection), (p.warning, p.paper), (p.warning, p.canvas), (p.warning, p.sidebar)] {
                    let a = luminance(fg), b = luminance(bg)
                    XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5)
                    XCTAssertEqual(bg.resolve(in: env).opacity, 1)
                }
            }
        }
    }

    @MainActor
    func testShortRepliesLeaveRoomForTheEntireMenu() {
        let message = Message(id: UUID(), role: .assistant, text: "OK", images: [], interrupted: false, model: nil)
        XCTAssertGreaterThanOrEqual(MiniLayout.menuSize, 24)
        for compact in [true, false] {
            let row = MessageRow(message: message, palette: Palette(.light, accent: .clay, glass: false),
                                 streaming: false, compact: compact, failure: nil, retry: nil,
                                 fork: {}, suggest: { _ in }, fontSize: 12)
            let size = NSHostingView(rootView: row.frame(width: 290)).fittingSize
            XCTAssertGreaterThanOrEqual(size.height, MiniLayout.menuSize)
            XCTAssertEqual(size.width, 290, accuracy: 1)
        }
    }
}

extension ActivityPanelTests {
    @MainActor
    func testUsageChartFitsMiniAndKeepsSmallSharesVisible() {
        XCTAssertTrue(tokenPercent(0.000001).hasPrefix("<"))
        XCTAssertTrue(tokenPercent(0.999999).hasPrefix(">"))
        XCTAssertFalse(tokenPercent(1).hasPrefix(">"))
        let row = ModelUsage(provider: "openai", model: "example", input: 1_234_567_891,
                             output: 0, cache: 0, tokens: 1_234_567_891, requests: 1, unpriced: 0, cost: 0)
        var partial = row
        partial.tokens += 1
        for sample in [row, partial] {
            let view = UsageChart(usage: UsageBreakdown([sample]), compact: true)
            let fit = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 286, height: 160))
            XCTAssertLessThanOrEqual(fit.width, 287)
            XCTAssertLessThanOrEqual(fit.height, 140)
        }
    }
}
