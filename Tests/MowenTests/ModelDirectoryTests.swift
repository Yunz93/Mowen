import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class ModelDirectoryTests: XCTestCase {
    @MainActor
    func testOnlyTheCurrentCredentialCanPopulateTheList() async throws {
        let list = ModelDirectory()
        func waitFor(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(2)
            while !condition() && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(condition())
        }
        func entry(_ id: String) -> PiCatalog.Entry {
            PiCatalog.Entry(id: id, name: id, endpoint:"https://local.invalid", levels:[.off], images:false)
        }
        let first = entry("one"), second = entry("two")
        var delayed: CheckedContinuation<[PiCatalog.Entry], Never>?
        var returned = false
        list.load(preferred: "one") {
            defer { returned = true }
            return await withCheckedContinuation { delayed = $0 }
        }
        try await waitFor { delayed != nil }
        XCTAssertEqual(list.phase, .loading)
        list.load(preferred:"two") { [first, second, second] }
        XCTAssertNil(list.selection)
        try await waitFor { list.phase == .ready }
        let old = try XCTUnwrap(delayed)
        old.resume(returning:[first])
        try await waitFor { returned }
        XCTAssertEqual(list.phase, .ready)
        XCTAssertEqual(list.entries.map(\.id), ["one","two"])
        XCTAssertEqual(list.selection?.id, "two")
        list.load(preferred:"two") { [] }
        try await waitFor { list.phase != .loading }
        XCTAssertEqual(list.phase, .empty)
        XCTAssertNil(list.selection)
        list.load(preferred:"two") { throw SetupError("example") }
        try await waitFor { list.phase != .loading }
        XCTAssertEqual(list.phase, .failed("example"))
        XCTAssertNil(list.selection)
        list.load(preferred:"missing") { [first] }
        try await waitFor { list.phase != .loading }
        XCTAssertEqual(list.selection?.id,"one")
        list.reset()
        XCTAssertEqual(list.phase, .waiting)
        XCTAssertNil(list.selection)
    }

    @MainActor
    func testCatalogReservesSpaceDuringInitialLoadingInBothWindowSizes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ChatStore(directory: folder)
        defer { store.shutdown() }
        for compact in [false,true] {
            let view = PiCatalogView(store:store,compact:compact,back:{},finish:{_ in})
            let size = NSHostingView(rootView:view).fittingSize
            XCTAssertEqual(size.width,compact ? 326 : 480,accuracy:1)
            XCTAssertEqual(size.height,compact ? 356 : 480,accuracy:1)
        }
    }
}
