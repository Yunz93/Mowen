// swift-tools-version: 5.10
// SPDX-License-Identifier: MPL-2.0
import PackageDescription
import Foundation

let native = ProcessInfo.processInfo.environment["MOWEN_NATIVE_DIR"] ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("backend/target/release").path

let package = Package(
    name: "Mowen",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CMowen"),
        .target(name: "ChatCore", dependencies: ["CMowen"], resources: [.copy("Brand"), .copy("Pi"), .process("Localization")], linkerSettings: [
            .unsafeFlags(["-L", native]),
            .linkedLibrary("mowen_backend"),
            .linkedLibrary("sqlite3"),
            .linkedFramework("Security", .when(platforms: [.macOS])),
            .linkedFramework("CoreFoundation", .when(platforms: [.macOS])),
            .linkedFramework("SystemConfiguration", .when(platforms: [.macOS]))
        ]),
        .testTarget(name: "ChatCoreTests", dependencies: ["ChatCore"])
    ]
)
#if os(macOS)
package.targets.append(.executableTarget(name: "Mowen", dependencies: ["ChatCore", "CMowen"], resources: [.copy("TerminalKit")]))
package.targets.append(.testTarget(name: "MowenTests", dependencies: ["Mowen", "ChatCore"]))
#endif
