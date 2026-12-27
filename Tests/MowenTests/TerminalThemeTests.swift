// SPDX-License-Identifier: MPL-2.0
import XCTest
import SwiftUI
import ChatCore
@testable import Mowen

final class TerminalThemeTests: XCTestCase {
    func testBaseColorsAndAccent() {
        let light = Palette(.light, accent: .clay, glass: true).terminalTheme
        let dark = Palette(.dark, accent: .clay, glass: true).terminalTheme
        XCTAssertEqual(light["background"], "#fcfcfd")
        XCTAssertEqual(light["foreground"], "#202125")
        XCTAssertEqual(light["cursor"], "#b94718")
        XCTAssertEqual(dark["background"], "#1c1d20")
        XCTAssertEqual(dark["foreground"], "#eeeff2")
        XCTAssertEqual(dark["cursor"], "#ff9966")
        for key in ["red", "green", "yellow", "blue", "magenta", "cyan"] {
            XCTAssertNotEqual(light[key], dark[key])
        }
    }

    func testCursorAndSelectionFollowAllAccents() throws {
        for scheme in [ColorScheme.light, .dark] {
            let themes = InkAccent.allCases.map { Palette(scheme, accent: $0, glass: false).terminalTheme }
            XCTAssertEqual(Set(themes.compactMap { $0["cursor"] }).count, InkAccent.allCases.count)
            for theme in themes {
                let cursor = try XCTUnwrap(theme["cursor"])
                XCTAssertEqual(theme["cursorAccent"], theme["background"])
                for key in ["selectionBackground", "selectionInactiveBackground"] {
                    XCTAssertTrue(try XCTUnwrap(theme[key]).hasPrefix(cursor))
                }
            }
        }
    }
}
