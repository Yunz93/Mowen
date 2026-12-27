// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import ChatCore

final class LocalizationTests: XCTestCase {
    func testSystemUsesPreferredLanguageAndExplicitChoiceWins() {
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["zh-Hans-CN"]), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["zh-Hant-TW", "en"]), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["en-US", "zh"]), .english)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: ["de-DE"]), .english)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguages: []), .english)
        XCTAssertEqual(AppLanguage.english.resolved(preferredLanguages: ["zh"]), .english)
        XCTAssertEqual(AppLanguage.simplifiedChinese.resolved(preferredLanguages: ["en"]), .simplifiedChinese)
    }

    func testPreferenceSurvivesRestartAndInvalidValuesFallBackToSystem() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = LanguageSettings(defaults: defaults)
        XCTAssertEqual(settings.selection, .system)
        for choice in [AppLanguage.english, .simplifiedChinese, .system] {
            settings.selection = choice
            XCTAssertEqual(LanguageSettings(defaults: defaults).selection, choice)
        }
        defaults.set("invalid", forKey: "interfaceLanguage")
        XCTAssertEqual(settings.selection, .system)
    }

    func testSetupErrorsLocalizeKnownMessagesAndPreserveUnknownDetails() {
        let error = SetupError("无法读取 MCP 服务。")
        XCTAssertEqual(error.localizedDescription, LanguageSettings.shared.resolved == .english
            ? "Can't read MCP servers." : "无法读取 MCP 服务。")
        let detail = "MCP: 计划 %@ 100%.json"
        XCTAssertEqual(SetupError(detail).localizedDescription, detail)
    }

    func testCatalogAndLiteralArguments() {
        XCTAssertEqual(InterfaceText.translate("新对话", language: .english), "New chat")
        XCTAssertEqual(InterfaceText.translate("新对话", language: .simplifiedChinese), "新对话")
        XCTAssertEqual(InterfaceText.translate("未收录", language: .english), "未收录")
        let filename = "新对话 %@ 100%.txt"
        XCTAssertEqual(tr("在「%@」中新建对话", filename), LanguageSettings.shared.resolved == .english
            ? "New chat in “\(filename)”" : "在「\(filename)」中新建对话")
    }
}
