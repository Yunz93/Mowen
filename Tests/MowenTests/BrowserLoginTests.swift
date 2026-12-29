// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import Mowen

final class BrowserLoginTests: XCTestCase {
    @MainActor
    func testOnlyOpenAIBrowserLoginOpensAutomatically() throws {
        func event(_ url: String, code: String? = nil) throws -> PiCatalogView.LoginEvent {
            var data = ["url": url]
            data["code"] = code
            return try JSONDecoder().decode(PiCatalogView.LoginEvent.self, from: JSONEncoder().encode(data))
        }
        let address = "https://auth.openai.com/oauth/authorize?state=example"
        let login = try event(address)
        for provider in ["openai", "openai-codex"] {
            XCTAssertEqual(login.browserLogin(for: provider)?.absoluteString, address)
        }
        XCTAssertNil(login.browserLogin(for: "other"))
        let device = try event(address, code: "example")
        XCTAssertNil(device.browserLogin(for: "openai-codex"))
        XCTAssertNotNil(device.link)
        for url in ["http://auth.openai.com", "https://auth.openai.com.example.org",
                    "https://auth.openai.com:8443", "https://user@auth.openai.com", "file:///tmp"] {
            XCTAssertNil(try event(url).browserLogin(for: "openai"), url)
        }
    }

    @MainActor
    func testLoginErrorsShowOnlySafeMessages() throws {
        func message(_ code: String) throws -> String {
            let data = try JSONEncoder().encode(["error": code])
            return try XCTUnwrap(JSONDecoder().decode(PiCatalogView.LoginEvent.self, from: data).failureMessage)
        }
        XCTAssertTrue(try message("token_403").contains("403"))
        XCTAssertNotEqual(try message("token_proxy"), try message("token_tls"))
        XCTAssertNotEqual(try message("code_expired"), try message("token_network"))
        XCTAssertFalse(try message("unexpected response secret").contains("secret"))
    }

    @MainActor
    func testCodexDeviceRetryUsesTheReportedMethodAndOnlyForRecoverableErrors() throws {
        func event(_ json: String) throws -> PiCatalogView.LoginEvent {
            try JSONDecoder().decode(PiCatalogView.LoginEvent.self, from: Data(json.utf8))
        }
        let choices = try event(#"{"choices":["Device","Browser"],"methods":["device_code","browser"]}"#)
        XCTAssertEqual(choices.deviceIndex, 0)
        XCTAssertNil(try event(#"{"choices":["Browser"],"methods":["browser","device_code"]}"#).deviceIndex)
        for code in ["token_403","token_web_403","token_region_403","token_denied_403","token_workspace_403"] {
            let failure = try event(#"{"error":"\#(code)"}"#)
            XCTAssertTrue(try XCTUnwrap(failure.failureMessage).contains("403"))
            XCTAssertEqual(failure.deviceRetry(provider: "openai-codex", usedDevice: false),
                           code == "token_403" || code == "token_web_403" ? .switchMethod : nil)
            XCTAssertNil(failure.deviceRetry(provider: "openai", usedDevice: false))
            XCTAssertNil(failure.deviceRetry(provider: "openai-codex", usedDevice: true))
        }
    }

    @MainActor
    func testOnlyExpiredOrTimedOutCodexDeviceAttemptsOfferRenewal() throws {
        for code in ["device_expired", "token_timeout", "code_expired", "device_unavailable", "login_failed"] {
            let data = try JSONEncoder().encode(["error": code])
            let event = try JSONDecoder().decode(PiCatalogView.LoginEvent.self, from: data)
            XCTAssertNotNil(event.failureMessage)
            let renewable = ["device_expired", "token_timeout", "code_expired"].contains(code)
            XCTAssertEqual(event.deviceRetry(provider: "openai-codex", usedDevice: true), renewable ? .renew : nil)
            XCTAssertNil(event.deviceRetry(provider: "openai-codex", usedDevice: false))
            XCTAssertNil(event.deviceRetry(provider: "other", usedDevice: true))
        }
    }
}
