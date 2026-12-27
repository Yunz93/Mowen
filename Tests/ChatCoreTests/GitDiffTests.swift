// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class GitDiffTests: XCTestCase {
    func testUnevenReplacementAndIndependentOffsets() {
        let diff = GitDiff(source: .working, patch: """
        --- a/file
        +++ b/file
        @@ -20,4 +22,3 @@ section
         same
        -first
        -second
        +new
         end
        @@ -120 +121,2 @@
        -obsolete
        +line
        +more
        """)
        XCTAssertEqual(diff.rows, [
            .range(before: tr("第 %@–%@ 行", "20", "23"), after: tr("第 %@–%@ 行", "22", "24")),
            .context(.init(number: 20, text: "same"), .init(number: 22, text: "same")),
            .change(.init(number: 21, text: "first"), .init(number: 23, text: "new")),
            .change(.init(number: 22, text: "second"), nil),
            .context(.init(number: 23, text: "end"), .init(number: 24, text: "end")),
            .range(before: tr("第 %@ 行", "120"), after: tr("第 %@–%@ 行", "121", "122")),
            .change(.init(number: 120, text: "obsolete"), .init(number: 121, text: "line")),
            .change(nil, .init(number: 122, text: "more"))
        ])
        XCTAssertEqual(diff.digits, 3)
        XCTAssertEqual(diff.added, 3)
        XCTAssertEqual(diff.removed, 3)
    }

    func testPrefixesBlankLinesAndNoNewlineMarkers() {
        let patch = "@@ -1 +1,2 @@\r\n--- old\r\n\\ No newline at end of file\n+\n+++ new\n\\ No newline at end of file\n"
        let diff = GitDiff(source: .working, patch: patch)
        XCTAssertEqual(diff.rows[1], .change(.init(number: 1, text: "-- old", noNewline: true),
                                             .init(number: 1, text: "")))
        XCTAssertEqual(diff.rows[2], .change(nil, .init(number: 2, text: "++ new", noNewline: true)))
    }

    func testPureAdditionAndDeletionStayOnOneSide() {
        let added = GitDiff(source: .untracked, patch: "@@ -0,0 +1 @@\n+杭州")
        XCTAssertEqual(added.rows, [.range(before: "—", after: tr("第 %@ 行", "1")), .change(nil, .init(number: 1, text: "杭州"))])
        let deleted = GitDiff(source: .staged, patch: "@@ -7 +6,0 @@\n-file")
        XCTAssertEqual(deleted.rows, [.range(before: tr("第 %@ 行", "7"), after: "—"), .change(.init(number: 7, text: "file"), nil)])
    }

    func testNonTextDiffs() {
        func parse(_ patch: String) -> [GitDiff.Row] { GitDiff(source: .staged, patch: patch).rows }
        XCTAssertEqual(parse("new file mode 100644\nBinary files /dev/null and b/x differ"), [.notice(tr("二进制文件变化，无法逐行比较。"))])
        XCTAssertEqual(parse("old mode 100644\nnew mode 100755"), [.notice(tr("文件模式  %@ → %@", "100644", "100755"))])
        XCTAssertEqual(parse("new file mode 100644"), [.notice(tr("新增空文件。"))])
        XCTAssertEqual(parse("deleted file mode 100644"), [.notice(tr("删除空文件。"))])
    }
}
