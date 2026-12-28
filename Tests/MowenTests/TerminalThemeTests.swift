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

    func testGlassChangesOnlyTheSurfaceAndRestoresOpaqueContrastWhenReduced() throws {
        for scheme in [ColorScheme.light, .dark] {
            for accent in InkAccent.allCases {
                let solid = Palette(scheme, accent: accent, glass: false)
                let glass = Palette(scheme, accent: accent, glass: true)
                let reduced = Palette(scheme, accent: accent, glass: true, reduceTransparency: true)
                XCTAssertEqual(solid, reduced)
                XCTAssertNotEqual(solid, glass)
                let canvas = try XCTUnwrap(solid.terminalTheme["background"])
                XCTAssertLessThan(glass.terminalOpacity, 1)
                XCTAssertEqual(reduced.terminalOpacity, 1)
                XCTAssertEqual(glass.terminalTheme["background"], canvas)
                XCTAssertEqual(glass.terminalTheme["cursorAccent"], canvas)
                for key in ["cursor", "foreground", "selectionBackground", "green", "blue"] {
                    XCTAssertEqual(glass.terminalTheme[key], solid.terminalTheme[key])
                }
            }
        }
    }

    @MainActor
    func testBrowserFitsNarrowInspectorWhileEditingOrShowingAnError() {
        let session = BrowserSession()
        session.edit("file:///not-allowed")
        session.navigate()
        XCTAssertNotNil(session.failure)
        for glass in [true, false] {
            let palette = Palette(.dark, accent: .ocean, glass: glass)
            let panel = InspectorBrowser(session: session).environment(\.inkPalette, palette)
            let controller = NSHostingController(rootView: panel)
            let size = controller.sizeThatFits(in: CGSize(width: 340, height: 360))
            XCTAssertLessThanOrEqual(size.width, 340)
            XCTAssertLessThanOrEqual(size.height, 360)
            XCTAssertEqual(session.address, "file:///not-allowed")
            XCTAssertFalse(session.hasPage)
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
