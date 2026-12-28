// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class ActivityPanelTests: XCTestCase {
    @MainActor
    func testActivityAndConnectionPanelsFitBothWindows() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChatStore(directory: root)
        defer { store.shutdown() }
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
            let center = ActivityCenter(store: store, compact: compact, close: {})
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
