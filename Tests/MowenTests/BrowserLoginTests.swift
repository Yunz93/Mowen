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
}
