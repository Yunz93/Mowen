// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import ChatCore

final class MessageMarkdownTests: XCTestCase {
    func testInlineFormattingLinksSoftBreaksAndEscapedMarkers() throws {
        let blocks = ReplyBlock.parse("**粗体** *斜体* ~~删除~~ `let a = 1`\n[文档](https://example.com) \\*原样\\*")
        guard case .body(let body) = try XCTUnwrap(blocks.first).content else { return XCTFail() }
        XCTAssertEqual(String(body.characters), "粗体 斜体 删除 let a = 1\n文档 *原样*")
        for intent: InlinePresentationIntent in [.stronglyEmphasized, .emphasized, .strikethrough, .code] {
            XCTAssertTrue(body.runs.contains { $0.inlinePresentationIntent?.contains(intent) == true })
        }
        XCTAssertEqual(body.runs.compactMap(\.link).first?.absoluteString, "https://example.com")
    }

    func testQuotedNestedListsAndTaskMarkers() {
        let blocks = ReplyBlock.parse("> 3. 第一项\n>    - [x] 通过\n>    - [ ] 等待\n> 4. 下一项\n\n---\n\n###### 末尾")
        XCTAssertEqual(blocks.map(\.quotes), [1, 1, 1, 1, 0, 0])
        XCTAssertEqual(blocks.map(\.depth), [1, 2, 2, 1, 0, 0])
        XCTAssertEqual(blocks.map(\.marker), [.number(3), .task(true), .task(false), .number(4), nil, nil])
        XCTAssertEqual(blocks.map(\.content), [.body("第一项"), .body("通过"), .body("等待"),
                                             .body("下一项"), .divider, .heading(6, "末尾")])
    }

    func testTablesKeepAlignmentInlineStylesEmptyCellsAndEscapedPipes() throws {
        let blocks = ReplyBlock.parse("| A | B | C |\n|:---|:---:|---:|\n| **加粗** | | a\\|b |\n| | `-1` | |\n\n下一段")
        guard case .table(let table) = try XCTUnwrap(blocks.first).content else { return XCTFail() }
        XCTAssertEqual(table.columns.map(\.alignment), [.left, .center, .right])
        XCTAssertEqual(table.rows.map { $0.map { String($0.characters) } },
                       [["A","B","C"], ["加粗","","a|b"], ["","-1",""]])
        XCTAssertEqual(table.rows[1][0].inlinePresentationIntent, .stronglyEmphasized)
        XCTAssertEqual(blocks.last?.content, .body("下一段"))
    }

    func testTableBreaksRespectCodeEscapesAndInlineFormatting() throws {
        let source = "| A | B |\n|---|---|\n| **上<br>下**<BR/><br />末 | `a<br>b` \\<br> |"
        guard case .table(let table) = try XCTUnwrap(ReplyBlock.parse(source).first).content else { return XCTFail() }
        XCTAssertEqual(String(table.rows[1][0].characters), "上\n下\n\n末")
        XCTAssertEqual(String(table.rows[1][1].characters), "a<br>b <br>")
        XCTAssertEqual(table.rows[1][0].runs.first?.inlinePresentationIntent, .stronglyEmphasized)
        XCTAssertEqual(table.rows[1][1].runs.first?.inlinePresentationIntent, .code)
    }

    func testStreamingCodeNeverParsesLiteralMarkdownInsideFence() {
        let code = "  # not a heading\n```\n\n**raw**"
        let partial = "~~~~md\n" + code
        let expected: [ReplyBlock.Content] = [.code(language: "md", text: code)]
        XCTAssertEqual(ReplyBlock.parse(partial).map(\.content), expected)
        XCTAssertEqual(ReplyBlock.parse(partial + "\n~~~~").map(\.content), expected)
    }

    func testImagesRemainLocalTextAndCustomSchemesAreInert() throws {
        let source = "![图片说明](https://example.com/a.png) [文件](file:///etc/hosts) [操作](app://open)"
        guard case .body(let text) = try XCTUnwrap(ReplyBlock.parse(source).first).content else { return XCTFail() }
        XCTAssertEqual(String(text.characters), "图片说明 文件 操作")
        XCTAssertTrue(text.runs.compactMap(\.imageURL).isEmpty)
        XCTAssertEqual(text.runs.compactMap(\.link).map(\.absoluteString), ["https://example.com/a.png"])
    }
}
