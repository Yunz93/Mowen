import XCTest
@testable import ChatCore

final class SetupTests: XCTestCase {
    private var temp: URL!
    private var installer: PiInstaller { PiInstaller(parent: temp.appendingPathComponent("Application Support"), home: temp) }

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: temp) }

    func testFirstLaunchAndProviderLinks() {
        var library = Library()
        XCTAssertTrue(Provider.needsWelcome(seen: false, locked: false, library: library))
        XCTAssertFalse(Provider.needsWelcome(seen: true, locked: false, library: library))
        XCTAssertFalse(Provider.needsWelcome(seen: false, locked: true, library: library))
        library.chats[0].service = Provider.gemini.service
        XCTAssertFalse(Provider.needsWelcome(seen: false, locked: false, library: library))
        library.chats[0].service = Provider.deepSeek.service
        library.chats[0].messages = [Message(id: UUID(), role: .user, text: "你好", images: [], interrupted: false, model: nil)]
        XCTAssertFalse(Provider.needsWelcome(seen: false, locked: false, library: library))
        for item in Provider.allCases where item != .custom {
            XCTAssertEqual(Provider.matching(item.service), item)
            XCTAssertEqual(item.keyPage?.scheme, "https")
        }
        let unknown = Service(endpoint: "https://api.openai.com.example.com/v1/chat/completions", model: "test")
        XCTAssertNil(Provider.matching(unknown).keyPage)
    }

    @MainActor
    func testFailedVerificationPreservesChat() async {
        let store = ChatStore(directory: temp)
        let current = store.library.current
        do {
            try await store.verify(Provider.openAI.service, key: "has space")
            XCTFail("Invalid key accepted")
        } catch { XCTAssertTrue(error.localizedDescription.contains("密钥")) }
        XCTAssertEqual(current, store.library.current)
        XCTAssertFalse(store.running(current.id))
        XCTAssertNil(store.storageError)
        XCTAssertTrue(store.failures.isEmpty)
    }

    func testPiIntegrityFailureAndCancellationCleanUp() async throws {
        for shouldCancel in [false, true] {
            do {
                _ = try await installer.install(using: { tool, args, _, _ in
                    if shouldCancel { throw CancellationError() }
                    XCTAssertTrue(["/usr/bin/curl", "/usr/bin/shasum"].contains(tool))
                    return "incorrect node.tgz"
                }, progress: { _ in })
                XCTFail("Installation unexpectedly succeeded")
            } catch is CancellationError { XCTAssertTrue(shouldCancel) }
            catch { XCTAssertTrue(error.localizedDescription.contains("校验失败")) }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: installer.parent.path).isEmpty)
        }
    }

    func testPiVersionAndExistingInstall() async throws {
        let fm = FileManager.default
        let target = installer
        let url = try await target.install(using: { tool, args, stage, _ in
            if tool == "/usr/bin/shasum" { return PiInstaller.node.checksum + "  node.tgz" }
            if tool == "/usr/bin/curl" {
                XCTAssertEqual(args.last, "https://nodejs.org/dist/v24.24.0/" + PiInstaller.node.archive)
            }
            if args.contains("ci") {
                XCTAssertTrue(args.contains("--ignore-scripts"))
                XCTAssertFalse(args.contains("-g"))
                let data = try Data(contentsOf: stage.appendingPathComponent("runtime/package-lock.json"))
                let lock = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                let packages = lock["packages"] as! [String: [String: Any]]
                XCTAssertEqual(packages["node_modules/@earendil-works/pi-coding-agent"]?["version"] as? String, PiInstaller.version)
                for (name, value) in packages where !name.isEmpty {
                    XCTAssertTrue((value["integrity"] as? String)?.hasPrefix("sha512-") == true)
                    XCTAssertTrue((value["resolved"] as? String)?.hasPrefix("https://registry.npmjs.org/") == true)
                }
            }
            return args.contains("--version") ? PiInstaller.version : ""
        }, progress: { _ in })
        XCTAssertTrue(fm.isExecutableFile(atPath: url.path))
        XCTAssertEqual(target.detect()?.path, url.path)
        XCTAssertTrue(target.isManaged(url))
        XCTAssertFalse(target.isManaged(temp.appendingPathComponent("bin/pi")))
        let before = try Data(contentsOf: url)
        do {
            _ = try await target.install(using: { _,_,_,_ in XCTFail("Existing install should not run"); return "" }, progress: { _ in })
            XCTFail("Should preserve existing install")
        } catch { XCTAssertTrue(error.localizedDescription.contains("已有")) }
        XCTAssertEqual(try Data(contentsOf: url), before)
        _ = try await PiInstaller.run(tool: "/bin/sh", args: ["-n", url.path], cwd: temp, timeout: 5)
    }

    func testPiRejectsWrongVersion() async throws {
        do {
            _ = try await installer.install(using: { tool,_,_,_ in
                tool == "/usr/bin/shasum" ? PiInstaller.node.checksum : "0.0.1"
            }, progress: { _ in })
            XCTFail("Expected version mismatch")
        } catch { XCTAssertTrue(error.localizedDescription.contains("版本")) }
        XCTAssertNil(installer.detect())
    }

    #if os(macOS)
    func testMacPiFreshInstall() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MOWEN_TEST_PI"] == "1")
        let url = try await installer.install { print($0) }
        let version = try await PiInstaller.run(tool: url.path, args: ["--version"], cwd: temp, timeout: 30)
        XCTAssertEqual(version, PiInstaller.version)
    }
    #endif
}
