// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class BrandTests: XCTestCase {
    func testEveryAppearanceHasDistinctIconAndMark() throws {
        var assets: Set<Data> = []
        for accent in InkAccent.allCases {
            for dark in [false, true] {
                let brand = Brand(accent: accent, dark: dark)
                for (url, size) in [(brand.iconURL, 1024), (brand.markURL, 192)] {
                    let data = try Data(contentsOf: XCTUnwrap(url))
                    XCTAssertEqual(Array(data.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
                    let dimensions = data.dropFirst(16).prefix(8)
                    let side = withUnsafeBytes(of: UInt32(size).bigEndian) { Array($0) }
                    XCTAssertEqual(Array(dimensions), side + side)
                    XCTAssertTrue(assets.insert(data).inserted)
                }
            }
        }
        XCTAssertEqual(assets.count, 16)
    }

    func testDefaultIconAndAccentPreferences() {
        XCTAssertEqual(Brand(accent: .clay, dark: false).iconURL?.lastPathComponent, "IconClayLight.png")
        XCTAssertEqual(InkAccent.allCases.map(\.rawValue), ["陶土", "海蓝", "松绿", "鸢紫"])
        XCTAssertEqual(Brand(accent: .pine, dark: true).markURL?.lastPathComponent, "MarkPineDark.png")
    }
}
