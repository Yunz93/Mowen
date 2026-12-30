// SPDX-License-Identifier: MPL-2.0
import XCTest

final class ScenarioTests: XCTestCase {
    struct Action: Decodable {
        let op, target, value: String
    }

    @MainActor func testScenario() throws {
        let encoded = try XCTUnwrap(Data(base64Encoded: "__ACTIONS__"))
        let actions = try JSONDecoder().decode([Action].self, from: encoded)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        for (index, action) in actions.enumerated() {
            if action.op == "restart" {
                app.terminate()
                app.launch()
                continue
            }
            let element = app.descendants(matching: .any).matching(identifier: action.target).firstMatch
            XCTAssertTrue(element.waitForExistence(timeout: 6), "未找到 \(action.target)")
            switch action.op {
            case "tap": element.tap()
            case "type":
                element.tap()
                element.typeText(action.value)
            case "expect":
                let expected = NSPredicate(format: "label == %@", action.value)
                let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expected, object: element)], timeout: 5)
                let attachment = XCTAttachment(screenshot: app.screenshot())
                attachment.name = "检查 \(index + 1)"
                attachment.lifetime = .keepAlways
                add(attachment)
                XCTAssertEqual(result, .completed, "\(action.target) 预期 \(action.value)，实际 \(element.label)")
            default: XCTFail("未批准的操作")
            }
        }
    }
}
