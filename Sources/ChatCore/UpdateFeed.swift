// SPDX-License-Identifier: MPL-2.0
import Foundation

package struct ReleaseVersion: Comparable, Sendable {
    package let value: String
    private let numbers: [Int]

    package let beta: Int?

    package static func installed(_ info: [String: Any]?) -> Self? {
        guard let info, let base = info["CFBundleShortVersionString"] as? String,
              let stable = Self(base), stable.beta == nil else { return nil }
        guard let marker = info["MowenBeta"] else { return stable }
        guard let sequence = marker as? String else { return nil }
        return Self(base + "-beta." + sequence)
    }

    package init?(_ value: String) {
        guard value.utf8.count <= 32 else { return nil }
        let fields = value.components(separatedBy: "-beta.")
        if fields.count == 2, let number = Int(fields[1]), number > 0, String(number) == fields[1] {
            beta = number
        } else if fields.count == 1 {
            beta = nil
        } else { return nil }
        let parts = fields[0].split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard parts.count == 3, parts.allSatisfy({ $0 >= 0 }),
              parts.map(String.init).joined(separator: ".") == fields[0] else { return nil }
        self.value = value
        numbers = parts
    }

    package static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.numbers != rhs.numbers { return lhs.numbers.lexicographicallyPrecedes(rhs.numbers) }
        guard let left = lhs.beta else { return false }
        return rhs.beta.map { left < $0 } ?? true
    }
}

package enum UpdateProduct: String, Sendable {
    case app, engine

    package var bundleName: String { self == .app ? "Mowen.app" : "MowenPi.bundle" }
    var identifier: String { self == .app ? "com.yunz93.mowen.chat" : "com.yunz93.mowen.pi" }

    func archive(_ version: ReleaseVersion) -> String {
        let base = self == .app ? "Mowen-\(version.value)" : "Mowen-Pi-\(version.value)-api\(PiRuntime.api)"
        return base + "-universal.zip"
    }
}

package struct UpdatePackage: Sendable {
    package let product: UpdateProduct
    package let version: ReleaseVersion
    let release: ReleaseVersion
    let digest: String
    var name: String { product.archive(version) }

    init(product: UpdateProduct, version: ReleaseVersion, release: ReleaseVersion, digest: String) throws {
        guard digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              product != .app || version == release else { throw UpdateFeed.invalid }
        self.product = product
        self.version = version
        self.release = release
        self.digest = digest
    }
}

package struct UpdateFeed {
    static let invalid = SetupError("更新信息无效，已停止更新。")
    static let unavailable = SetupError("无法读取更新信息，请稍后重试。")
    private static let base = "https://github.com/Yunz93/Mowen/releases"
    private static let session = URLSession(configuration: .ephemeral)

    static func releaseTag(_ url: URL) throws -> ReleaseVersion {
        let prefix = base + "/tag/v"
        guard url.absoluteString.hasPrefix(prefix),
              let version = ReleaseVersion(String(url.absoluteString.dropFirst(prefix.count))), version.beta == nil else { throw invalid }
        return version
    }

    static func indexedVersion(_ data: Data, stable: ReleaseVersion) throws -> ReleaseVersion {
        struct Asset: Decodable { let name: String }
        struct Entry: Decodable {
            let tag_name: String, draft: Bool, prerelease: Bool, assets: [Asset]
        }
        struct Index: Decodable { let schemaVersion: Int, releases: [Entry] }
        guard data.count <= 512 * 1024,
              let index = try? JSONDecoder().decode(Index.self, from: data),
              index.schemaVersion == 1 else { throw invalid }
        return index.releases.reduce(stable) { best, entry in
            guard !entry.draft, entry.tag_name.hasPrefix("v"),
                  let version = ReleaseVersion(String(entry.tag_name.dropFirst())),
                  entry.prerelease == (version.beta != nil), version > best else { return best }
            let zip = UpdateProduct.app.archive(version)
            let assets = Set(entry.assets.map(\.name))
            return assets.contains(zip) && assets.contains(zip + ".sha256") ? version : best
        }
    }

    package static func latest(includingBeta: Bool = false) async throws -> ReleaseVersion {
        var request = URLRequest(url: URL(string: base + "/latest")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let url = response.url else { throw unavailable }
        let stable = try releaseTag(url)
        guard includingBeta else { return stable }
        let index = URL(string: "https://raw.githubusercontent.com/Yunz93/Mowen/updater-index/releases.json")!
        let (data, result) = try await session.data(for: URLRequest(
            url: index, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
        guard (result as? HTTPURLResponse)?.statusCode == 200, result.url == index else { throw unavailable }
        return try indexedVersion(data, stable: stable)
    }

    private static func asset(_ filename: String, release: ReleaseVersion) -> URL {
        URL(string: base + "/download/v\(release.value)/" + filename)!
    }

    private static func checked(_ response: URLResponse) throws -> Int {
        let hosts = ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com",
                     "github-releases.githubusercontent.com"]
        guard let http = response as? HTTPURLResponse, let url = http.url,
              url.scheme == "https", let host = url.host, hosts.contains(host) else { throw invalid }
        return http.statusCode
    }

    package static func package(for product: UpdateProduct, release: ReleaseVersion) async throws -> UpdatePackage? {
        let file = product == .app ? product.archive(release) + ".sha256" : "Mowen-Pi-api\(PiRuntime.api).json"
        let request = URLRequest(url: asset(file, release: release), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await session.data(for: request)
        let status = try checked(response)
        if status == 404 { return nil }
        guard status == 200 else { throw unavailable }
        return try parse(data, product: product, release: release)
    }

    static func parse(_ data: Data, product: UpdateProduct, release: ReleaseVersion) throws -> UpdatePackage {
        guard data.count <= 4096 else { throw invalid }
        if product == .app {
            let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
            let digest = String(line.prefix(64))
            guard line == digest + "  " + product.archive(release) else { throw invalid }
            return try UpdatePackage(product: product, version: release, release: release, digest: digest)
        }
        struct Engine: Decodable { let api: Int, version: String, sha256: String }
        guard let record = try? JSONDecoder().decode(Engine.self, from: data), record.api == PiRuntime.api,
              let version = ReleaseVersion(record.version), version.beta == nil else { throw invalid }
        return try UpdatePackage(product: product, version: version, release: release, digest: record.sha256)
    }

    package static func download(_ package: UpdatePackage,
                                 progress: @escaping @Sendable (DownloadProgress) -> Void) async throws -> URL {
        let request = URLRequest(url: asset(package.name, release: package.release), timeoutInterval: 90)
        let observer = UpdateDownloadObserver(report: progress)
        let (file, response) = try await session.download(for: request, delegate: observer)
        do {
            try Task.checkCancellation()
            guard try checked(response) == 200 else { throw SetupError("更新包下载失败，请重试。") }
            if let count = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                progress(DownloadProgress(received: Int64(count), total: response.expectedContentLength))
            }
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }
}
