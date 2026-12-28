// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class ActivityTests: XCTestCase {
    func testLegacyScopesAndExplicitProjectGrants() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = PiRuntime(parent: root)
        try FileManager.default.createDirectory(at: runtime.agent, withIntermediateDirectories: true)
        let project = UUID()
        let legacy = #"{"id":"\#(UUID())","name":"sample","version":"1","kind":"插件","npm":false,"source":"","enabled":true}"#
        try Data("[\(legacy)]".utf8).write(to: root.appendingPathComponent("resources.json"))
        let item = try XCTUnwrap(runtime.resources().first)
        XCTAssertTrue(item.scope.allows(nil))
        let limited = ExtensionScope(enabled: true, projects: [project])
        try runtime.setScope(limited, for: item)
        XCTAssertThrowsError(try runtime.setScope(.init(enabled: false), for: item))
        let saved = try XCTUnwrap(runtime.resources().first)
        XCTAssertTrue(saved.scope.allows(project))
        XCTAssertFalse(saved.scope.allows(UUID()))
        XCTAssertFalse(saved.scope.allows(nil))
        XCTAssertFalse(ExtensionScope(enabled: true, projects: []).allows(project))
        XCTAssertFalse(ExtensionScope(enabled: false, projects: [project]).allows(project))
    }

    func testMCPPreservesOldGrantsAndDisablesReplacements() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = PiRuntime(parent: root)
        try FileManager.default.createDirectory(at: runtime.agent, withIntermediateDirectories: true)
        let legacy = #"{"mcpServers":{"old":{"command":"old"},"off":{"command":"off","enabled":false}}}"#
        try Data(legacy.utf8).write(to: runtime.mcpFile)
        try runtime.saveMCP(#"{"mcpServers":{"old":{"command":"old"},"off":{"command":"off"},"new":{"command":"new","enabled":true}}}"#)
        let original = try runtime.mcpText()
        let before = try MCPPermissions(original)
        XCTAssertTrue(before.scope(for: "old").allows(nil))
        XCTAssertFalse(before.scope(for: "new").enabled)
        XCTAssertFalse(before.scope(for: "off").enabled)
        let limited = ExtensionScope(enabled: true, projects: [UUID()])
        try runtime.setMCPScope(limited, for: "new", expected: original)
        XCTAssertThrowsError(try runtime.setMCPScope(limited, for: "old", expected: original))
        try runtime.saveMCP(#"{"mcpServers":{"old":{"command":"replacement"},"new":{"command":"new"}}}"#)
        let after = try MCPPermissions(runtime.mcpText())
        XCTAssertEqual(after.scope(for: "new"), limited)
        XCTAssertFalse(after.scope(for: "old").enabled)
        XCTAssertThrowsError(try MCPPermissions(#"{"mcpServers":{},"mowenProjects":false}"#))
        try Data("{".utf8).write(to: runtime.mcpFile)
        try runtime.saveMCP(legacy)
        XCTAssertFalse(try MCPPermissions(runtime.mcpText()).scope(for: "old").enabled)
    }

    func testMTokenAndCurrencyBreakdownPreserveSmallAndLegacyValues() throws {
        XCTAssertEqual(ModelUsage.millions(1), Decimal(string: "0.000001")!.formatted())
        XCTAssertEqual(ModelUsage.millions(1_000_000), "1")
        XCTAssertEqual(ModelUsage.millions(1_230_000), Decimal(string: "1.23")!.formatted())
        let legacy = try JSONDecoder().decode(ModelUsage.self, from: Data(
            #"{"provider":"zai","model":"glm-5.4","input":1,"output":2,"cache":3,"tokens":6,"requests":1,"unpriced":0,"cost":123}"#.utf8))
        var usd = legacy, cny = legacy, unavailable = legacy
        usd.currency = "USD"; usd.cost = 0.000000003
        cny.currency = "CNY"; cny.cost = 2
        unavailable.currency = "CNY"; unavailable.unpriced = 1; unavailable.cost = 0
        var chat = Conversation()
        chat.meter = [legacy, usd, cny, unavailable]
        let rows = ModelUsage.report([chat])
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.first?.unpriced, 1)
        XCTAssertTrue(ModelUsage.estimates([legacy, unavailable]).isEmpty)
        XCTAssertEqual(Set(rows.map(\.key)).count, 3)
        XCTAssertEqual(ModelUsage.estimates(rows), [ModelUsage.amount(usd.cost, currency: "USD"),
                                                   ModelUsage.amount(2, currency: "CNY")])
        XCTAssertNil(ModelUsage.equivalent([legacy, unavailable]))
        XCTAssertEqual(ModelUsage.equivalent(rows), ModelUsage.amount(usd.cost, currency: "USD") + " · " +
                       ModelUsage.amount(2, currency: "CNY"))
        XCTAssertNotEqual(ModelUsage.amount(usd.cost, currency: "USD"), ModelUsage.amount(0, currency: "USD"))
    }

    func testTaskPriorityAndMeterDoNotDoubleCountSessionHistory() throws {
        var chat = Conversation()
        XCTAssertNil(ActivityState.resolve(chat, approval: false, running: false, failed: false))
        XCTAssertEqual(ActivityState.resolve(chat, approval: true, running: true, failed: false), .approval)
        chat.queued = [Message(id: UUID(), role: .user, text: "next", images: [], interrupted: false, model: nil)]
        XCTAssertEqual(ActivityState.resolve(chat, approval: false, running: false, failed: false), .queued)
        XCTAssertEqual(ActivityState.resolve(chat, approval: false, running: true, failed: false), .running)
        XCTAssertEqual(ActivityState.resolve(chat, approval: false, running: false, failed: true), .failed)
        chat.usage = SessionUsage(tokens: 1000, window: 100, calls: 5, compactions: 1, context: nil, cost: 3)
        XCTAssertTrue(ModelUsage.report([chat]).isEmpty)
        func sample(_ id: String) -> ModelUsage {
            .init(provider: id, model: "same", input: 2, output: 3, cache: 4, tokens: 9, requests: 2, unpriced: 1, cost: 0.5)
        }
        chat.meter = [sample("one"), sample("two")]
        var second = Conversation()
        second.meter = [sample("one")]
        let rows = ModelUsage.report([chat, second])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].provider, "one")
        XCTAssertEqual(rows[0].tokens, 18)
        XCTAssertEqual(rows[0].unpriced, 2)
        XCTAssertEqual(rows[0].requests, 4)
        XCTAssertEqual(rows[0].cost, 1)
    }
}

extension ActivityTests {
    func testModelSharesCombineCurrenciesButKeepProviderAndBillingRows() {
        let rows = [("a", "USD", 35), ("b", "CNY", 40), ("a", "CNY", 25)].map { provider, currency, count in
            ModelUsage(provider: provider, model: "same", input: UInt64(count - 10), output: 7, cache: 3,
                       tokens: UInt64(count), requests: 1, unpriced: 0, cost: 1, currency: currency)
        }
        let report = UsageBreakdown(rows)
        XCTAssertEqual(report.total, 100)
        XCTAssertEqual(report.counts, [.input: 70, .output: 21, .cache: 9, .other: 0])
        XCTAssertEqual(report.models.map(\.tokens), [60, 40])
        XCTAssertEqual(report.models.first?.rows, [rows[0], rows[2]])
        XCTAssertEqual(report.share(60), 0.6, accuracy: 0.00001)
        XCTAssertEqual(ModelUsage.estimates(rows), ModelUsage.estimates(report.models.flatMap(\.rows)))
    }

    func testUnclassifiedAndEmptyUsage() {
        XCTAssertTrue(UsageBreakdown([]).models.isEmpty)
        XCTAssertEqual(UsageBreakdown([]).share(0), 0)
        let partial = ModelUsage(provider: "a", model: "mini", input: 4, output: 1, cache: 2,
                                 tokens: 10, requests: 1, unpriced: 1, cost: 0)
        var overlapping = partial
        overlapping.input = 9
        let report = UsageBreakdown([partial, overlapping])
        XCTAssertEqual(report.counts, [.input: 4, .output: 1, .cache: 2, .other: 13])
        XCTAssertEqual(report.total, 20)
        XCTAssertEqual(report.counts.values.reduce(0, +), report.total)
        XCTAssertEqual(report.models.map(\.tokens).reduce(0, +), report.total)
    }
}
