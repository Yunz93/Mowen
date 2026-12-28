// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI
import XCTest
@testable import Mowen

final class SplitDiffTests: XCTestCase {
    @MainActor
    func testConsecutiveChangesFillBothColumnsUpToTheirEdges() throws {
        let patch = "@@ -1,5 +1,5 @@\n" + String(repeating: "-old\n", count: 5) + String(repeating: "+new\n", count: 5)
        let diff = GitDiff(source: .working, patch: patch)
        for large in [false, true] {
            let palette = Palette(large ? .dark : .light, accent: .clay, glass: false)
            let panel = SplitDiff(diff: diff, large: large, path: "file", review: ReviewSession())
                .frame(width: large ? 800 : 310, height: 220)
                .environment(\.inkPalette, palette)
            let host = NSHostingView(rootView: panel)
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)

            // Sample the empty padding on either side of each column, away from text and rules.
            let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
            let inset = Int(2 * scale)
            let middle = bitmap.pixelsWide / 2
            for x in [inset, middle - inset - 1, middle + inset, bitmap.pixelsWide - inset - 1] {
                var run = 0, longest = 0
                for y in 0..<bitmap.pixelsHigh {
                    let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    let red = color.redComponent - color.greenComponent
                    let tinted = x < middle ? red > 0.015 : red < -0.015
                    run = tinted ? run + 1 : 0
                    longest = max(longest, run)
                }
                XCTAssertGreaterThanOrEqual(CGFloat(longest) / scale, 100, "x=\(x), large=\(large)")
            }
        }
    }
}
