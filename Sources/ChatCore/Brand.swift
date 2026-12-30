// SPDX-License-Identifier: MPL-2.0
import Foundation

package enum InkAccent: String, CaseIterable {
    case clay = "陶土", ocean = "海蓝", pine = "松绿", violet = "鸢紫"

    fileprivate var assetName: String {
        switch self {
        case .clay: return "Clay"
        case .ocean: return "Ocean"
        case .pine: return "Pine"
        case .violet: return "Violet"
        }
    }
}

package struct Brand: Hashable {
    package let accent: InkAccent
    package let dark: Bool

    package init(accent: InkAccent, dark: Bool) {
        self.accent = accent
        self.dark = dark
    }

    package var iconURL: URL? { resource("Icon") }
    package var markURL: URL? { resource("Mark") }
    package static var botPortraitsURL: URL? { png("BotPortraits") }

    private func resource(_ kind: String) -> URL? {
        Self.png(kind + accent.assetName + (dark ? "Dark" : "Light"))
    }

    private static func png(_ name: String) -> URL? {
        // The packaged app copies Brand directly into Contents/Resources.
        // SwiftPM provides a separate bundle for local development and tests.
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Brand")
        }
        return Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Brand")
    }
}
