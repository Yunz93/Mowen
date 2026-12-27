// SPDX-License-Identifier: MPL-2.0
import Foundation

package struct ReviewNote: Identifiable, Equatable {
    package let id = UUID()
    package let path: String
    private let source: GitDiff.Source
    private let before: Bool
    package let number: Int
    package let quote: String
    package var body = ""

    package init(path: String, source: GitDiff.Source, before: Bool, line: GitDiff.Line) {
        self.path = path
        self.source = source
        self.before = before
        number = line.number
        quote = String(line.text.prefix(1000))
    }

    package var side: String { tr(source.rawValue) + (before ? tr(" · 修改前") : tr(" · 修改后")) }
    package var location: String { tr("%@ · %@ · 第 %@ 行", path, side, String(number)) }
    package static func batch(_ notes: [Self]) -> String {
        tr("请逐条检查以下审查意见，核对当前文件后处理。\n\n") + notes.map {
            tr("%@\n原文  %@\n意见  %@", $0.location, $0.quote, $0.body)
        }.joined(separator: "\n\n")
    }
}

package enum CodeTokens {
    private static let lexer = try! NSRegularExpression(pattern: #"//.*|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[\p{L}\p{N}_]+|\s+|."#)
    package static func words(_ text: String) -> [String] {
        lexer.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }
    package static func changed(_ words: [String], from other: String?) -> Set<Int> {
        guard let other, words.count <= 256, other.utf8.count <= 4096 else { return [] }
        let original = self.words(other)
        guard original.count <= 256 else { return [] }
        return Set(words.difference(from: original).insertions.compactMap {
            if case let .insert(offset, _, _) = $0 { return offset }
            return nil
        })
    }
}
