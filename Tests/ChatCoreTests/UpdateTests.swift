// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class UpdateTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testTransferUsesKnownLengthsOnly() {
        XCTAssertNil(DownloadProgress().fraction)
        XCTAssertNil(DownloadProgress(received: 100, total: -1).fraction)
        XCTAssertNil(DownloadProgress(received: 101, total: 100).fraction)
        XCTAssertEqual(DownloadProgress(received: -1, total: 20).fraction, 0)
        XCTAssertEqual(DownloadProgress(received: 30, total: 40).fraction, 0.75)
        XCTAssertEqual(DownloadProgress(received: 40, total: 40).fraction, 1)
    }

    func testStableTagsAndIndependentVersions() throws {
        let version = try XCTUnwrap(ReleaseVersion("1.10.2"))
        XCTAssertGreaterThan(version, try XCTUnwrap(ReleaseVersion("1.9.101")))
        XCTAssertLessThan(version, try XCTUnwrap(ReleaseVersion("2.0.0")))
        for bad in ["", "v1.2.3", "1.02.3", "0.-1.2", "1.2", "1.2.3\n", "1.2.3-beta", "1.2.3/../"] {
            XCTAssertNil(ReleaseVersion(bad))
        }
        let prefix = "https://github.com/Yunz93/Mowen/releases/tag/v"
        XCTAssertEqual(try UpdateFeed.releaseTag(XCTUnwrap(URL(string: prefix + "1.10.2"))), version)
        for url in ["https://example.org/releases/tag/v2.0.0", prefix + "2.0.0-rc1", prefix + "2.0.0?other"] {
            XCTAssertThrowsError(try UpdateFeed.releaseTag(XCTUnwrap(URL(string: url))))
        }
        let sha = String(repeating: "b", count: 64)
        let line = Data("\(sha)  Mowen-1.10.2-universal.zip\n".utf8)
        let app = try UpdateFeed.parse(line, product: .app, release: version)
        XCTAssertEqual(app.version, version)
        XCTAssertThrowsError(try UpdateFeed.parse(line, product: .app, release: XCTUnwrap(ReleaseVersion("1.10.3"))))
        func parse(api: Int, digest: String) throws -> UpdatePackage {
            let data = try JSONSerialization.data(withJSONObject: ["api": api, "version": "1.15.3", "sha256": digest])
            return try UpdateFeed.parse(data, product: .engine, release: version)
        }
        let engine = try parse(api: PiRuntime.api, digest: sha)
        XCTAssertEqual(engine.name, "Mowen-Pi-1.15.3-api\(PiRuntime.api)-universal.zip")
        XCTAssertThrowsError(try parse(api: PiRuntime.api + 1, digest: sha))
        XCTAssertThrowsError(try parse(api: PiRuntime.api, digest: "invalid"))
    }

    func testBetaChannelAndSignedVersion() throws {
        let beta = try XCTUnwrap(ReleaseVersion("2.0.0-beta.10"))
        let stable = try XCTUnwrap(ReleaseVersion("2.0.0"))
        let prior = try XCTUnwrap(ReleaseVersion("1.4.1"))
        XCTAssertLessThan(prior, beta)
        XCTAssertLessThan(try XCTUnwrap(ReleaseVersion("2.0.0-beta.2")), beta)
        XCTAssertLessThan(beta, stable)
        XCTAssertEqual(ReleaseVersion.installed(["CFBundleShortVersionString": "2.0.0", "MowenBeta": "10"]), beta)
        XCTAssertEqual(ReleaseVersion.installed(["CFBundleShortVersionString": "2.0.0"]), stable)
        XCTAssertNil(ReleaseVersion.installed(["CFBundleShortVersionString": "2.0.0", "MowenBeta": 10]))
        for bad in ["0","01","1.1","-1","+1","1/","1-beta.2"] {
            XCTAssertNil(ReleaseVersion("2.0.0-beta." + bad))
        }
        XCTAssertThrowsError(try UpdateFeed.releaseTag(XCTUnwrap(URL(
            string: "https://github.com/Yunz93/Mowen/releases/tag/v2.0.0-beta.10"))))
        let digest = String(repeating: "a", count: 64)
        let line = Data("\(digest)  Mowen-2.0.0-beta.10-universal.zip\n".utf8)
        XCTAssertEqual(try UpdateFeed.parse(line, product: .app, release: beta).version, beta)
        XCTAssertThrowsError(try UpdateFeed.parse(line, product: .app, release: stable))
        let engine = try JSONSerialization.data(withJSONObject: [
            "api": PiRuntime.api, "version": beta.value, "sha256": digest])
        XCTAssertThrowsError(try UpdateFeed.parse(engine, product: .engine, release: beta))
        func entry(_ v: String, draft: Bool = false, pre: Bool = true, complete: Bool = true) -> [String: Any] {
            let zip = "Mowen-\(v)-universal.zip"
            return ["tag_name": "v" + v, "draft": draft, "prerelease": pre,
                    "assets": (complete ? [zip, zip + ".sha256"] : [zip]).map { ["name": $0] }]
        }
        let rows = [entry("2.0.0-beta.10"), entry("2.0.0-beta.2"), entry("3.0.0"),
                    entry("4.0.0-beta.1", draft: true), entry("4.0.0-beta.2", pre: false),
                    entry("4.0.0-beta.3", complete: false)]
        let data = try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "releases": rows])
        XCTAssertEqual(try UpdateFeed.indexedVersion(data, stable: prior), beta)
        XCTAssertEqual(try UpdateFeed.indexedVersion(data, stable: stable), stable)
        XCTAssertThrowsError(try UpdateFeed.indexedVersion(Data("{}".utf8), stable: prior))
    }

    func testChecksumAndAtomicReplacement() throws {
        let dir = try folder()
        let old = dir.appendingPathComponent("current"), fresh = dir.appendingPathComponent("candidate")
        try Data("old".utf8).write(to: old)
        try Data("abc".utf8).write(to: fresh)
        let sha = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        try UpdateInstaller.checkDigest(fresh, expected: sha)
        XCTAssertThrowsError(try UpdateInstaller.checkDigest(old, expected: sha))
        XCTAssertThrowsError(try UpdateInstaller.exchange(dir.appendingPathComponent("missing"), with: old))
        XCTAssertEqual(try String(contentsOf: old), "old")
        try UpdateInstaller.exchange(fresh, with: old)
        XCTAssertEqual(try String(contentsOf: old), "abc")
        XCTAssertEqual(try String(contentsOf: fresh), "old")
    }

    func testUntrustedEngineCannotOverrideBundle() throws {
        let root = try folder()
        let version = try XCTUnwrap(ReleaseVersion("999.0.1"))
        let invalid = root.appendingPathComponent("Untrusted.bundle")
        try FileManager.default.createDirectory(at: invalid, withIntermediateDirectories: true)
        try UpdateInstaller.installEngine(invalid, version: version, parent: root)
        XCTAssertNil(UpdateInstaller.activeEngine(in: root))
        let runtime = PiRuntime(parent: root)
        XCTAssertTrue(runtime.isBundled)
        XCTAssertEqual(runtime.activeVersion, PiRuntime.version)
        try UpdateInstaller.restoreBundled(runtime: runtime)
        XCTAssertNil(UpdateInstaller.activeEngine(in: root))
    }

    func testBundledUpdateArtifactsWhenProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["MOWEN_TEST_UPDATES"] else {
            throw XCTSkip("Requires local test packages")
        }
        let base = URL(fileURLWithPath: path)
        let version = try XCTUnwrap(ReleaseVersion(PiRuntime.version))
        XCTAssertThrowsError(try UpdateInstaller.verify(base.appendingPathComponent("MowenPi.bundle"),
                                                        product: .engine, version: version))
        let manifest = base.appendingPathComponent("Mowen.app/Contents/Info.plist")
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: manifest), format: nil)
        let app = try XCTUnwrap(ReleaseVersion.installed(info as? [String: Any]))
        XCTAssertThrowsError(try UpdateInstaller.verify(base.appendingPathComponent("Mowen.app"), product: .app, version: app))
        let signed = base.appendingPathComponent("signed/Mowen.app")
        if FileManager.default.fileExists(atPath: signed.path) {
            try UpdateInstaller.verify(signed, product: .app, version: app)
            XCTAssertThrowsError(try UpdateInstaller.verify(signed, product: .engine, version: app))
            XCTAssertThrowsError(try UpdateInstaller.verify(signed, product: .app, version: version))
        }
        let engine = base.appendingPathComponent("signed/MowenPi.bundle")
        if FileManager.default.fileExists(atPath: engine.path) {
            try UpdateInstaller.verify(engine, product: .engine, version: version)
            XCTAssertThrowsError(try UpdateInstaller.verify(engine, product: .app, version: version))
        }
    }

    func testLiveReleaseMetadataWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["MOWEN_CHECK_RELEASE"] == "1" else {
            throw XCTSkip("Live release check disabled")
        }
        let latest = try await UpdateFeed.latest()
        if let expected = ProcessInfo.processInfo.environment["MOWEN_CHECK_BETA"] {
            let selected = try await UpdateFeed.latest(includingBeta: true)
            XCTAssertEqual(selected.value, expected)
            let package = try await UpdateFeed.package(for: .app, release: selected)
            XCTAssertEqual(package?.version, selected)
            print("Beta", selected.value)
        }
        let pi = try await UpdateFeed.package(for: .engine, release: latest)
        print("Mowen", latest.value, "Pi", pi?.version.value ?? "no standalone package")
    }
}
