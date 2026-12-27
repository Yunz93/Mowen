// SPDX-License-Identifier: MPL-2.0
import Foundation

/// A pair of versions of a single path. The index can differ from both HEAD and disk.
package struct GitDiff: Sendable {
    package enum Source: String, Sendable {
        case staged = "已暂存"
        case working = "工作区"
        case untracked = "新文件"
    }

    package struct Line: Equatable, Sendable {
        package let number: Int
        package let text: String
        package var noNewline = false
    }

    package enum Row: Equatable, Sendable {
        case range(before: String, after: String)
        case context(Line, Line)
        case change(Line?, Line?)
        case notice(String)
    }

    package struct Hunk: Equatable, Sendable {
        let source: Source
        let patch: Data
        package var staged: Bool { source == .staged }
    }

    // Keep Git's exact bytes, including CRLF and missing-final-newline markers.
    // File creation, deletion, mode changes and submodules are whole-file operations.
    package private(set) var hunks: [Int: Hunk] = [:]
    package let source: Source
    package private(set) var rows: [Row] = []
    package private(set) var added = 0
    package private(set) var removed = 0
    package private(set) var digits = 1

    package init(source: Source, patch: String) {
        self.source = source
        let starts = patch.indices.filter { index in
            patch[index] == "@" && (index == patch.startIndex || ["\n", "\r\n"].contains(patch[patch.index(before: index)]))
                && patch[index...].hasPrefix("@@ ")
        }
        let header = patch[..<(starts.first ?? patch.endIndex)]
        let regular = source != .untracked && header.hasPrefix("diff --git ") &&
            header.contains("\n--- a/") && header.contains("\n+++ b/") &&
            !header.contains("\nold mode ") && !header.contains(" 160000\n") && !header.contains(" 120000\n")
        var ordinal = 0
        var old = 0, new = 0
        var inHunk = false
        var deleted: [Line] = []
        var inserted: [Line] = []
        var oldMode: Substring?
        var emptyMessage = tr("没有文本差异。")

        func flush(_ rows: inout [Row]) {
            for index in 0..<max(deleted.count, inserted.count) {
                rows.append(.change(index < deleted.count ? deleted[index] : nil,
                                    index < inserted.count ? inserted[index] : nil))
            }
            deleted.removeAll(keepingCapacity: true)
            inserted.removeAll(keepingCapacity: true)
        }

        for raw in patch.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            if raw.hasPrefix("@@ ") {
                flush(&rows)
                if regular, starts.indices.contains(ordinal) {
                    let end = ordinal + 1 < starts.count ? starts[ordinal + 1] : patch.endIndex
                    var bytes = Data(header.utf8)
                    bytes.append(contentsOf: patch[starts[ordinal]..<end].utf8)
                    hunks[rows.count] = Hunk(source: source, patch: bytes)
                }
                ordinal += 1
                let parts = raw.split(separator: " ", maxSplits: 3)
                guard parts.count == 4, let left = Self.range(parts[1], prefix: "-"),
                      let right = Self.range(parts[2], prefix: "+") else {
                    rows.append(.notice(tr("无法识别差异片段。")))
                    inHunk = false
                    continue
                }
                old = left.start
                new = right.start
                digits = max(digits, String(max(left.end, right.end)).count)
                rows.append(.range(before: left.label, after: right.label))
                inHunk = true
                continue
            }
            if !inHunk {
                if raw.hasPrefix("Binary files ") || raw.hasPrefix("GIT binary patch") {
                    rows.append(.notice(tr("二进制文件变化，无法逐行比较。")))
                } else if raw.hasPrefix("old mode ") {
                    oldMode = raw.dropFirst(9)
                } else if raw.hasPrefix("new mode "), let oldMode {
                    rows.append(.notice(tr("文件模式  %@ → %@", String(oldMode), String(raw.dropFirst(9)))))
                } else if raw.hasPrefix("new file mode ") {
                    emptyMessage = tr("新增空文件。")
                } else if raw.hasPrefix("deleted file mode ") {
                    emptyMessage = tr("删除空文件。")
                } else if raw.hasPrefix("Unmerged path ") || raw.hasPrefix("diff --cc ") || raw.hasPrefix("diff --combined ") {
                    emptyMessage = tr("文件存在合并冲突，请在终端查看。")
                }
                continue
            }
            // Interpret prefixes only within a hunk: a source line may itself start with ++ or --.
            let text = String(raw.dropFirst())
            switch raw.first {
            case "-":
                deleted.append(Line(number: old, text: text))
                old += 1
                removed += 1
            case "+":
                inserted.append(Line(number: new, text: text))
                new += 1
                added += 1
            case " ":
                flush(&rows)
                rows.append(.context(Line(number: old, text: text), Line(number: new, text: text)))
                old += 1
                new += 1
            case "\\":
                if !inserted.isEmpty { inserted[inserted.count - 1].noNewline = true }
                else if !deleted.isEmpty { deleted[deleted.count - 1].noNewline = true }
                else if case .context(var left, var right) = rows.last {
                    left.noNewline = true
                    right.noNewline = true
                    rows[rows.count - 1] = .context(left, right)
                }
            default: break
            }
        }
        flush(&rows)
        if rows.isEmpty { rows.append(.notice(emptyMessage)) }
    }

    private static func range(_ token: Substring, prefix: Character) -> (start: Int, end: Int, label: String)? {
        let parts = token.dropFirst().split(separator: ",")
        guard token.first == prefix, let first = parts.first, let start = Int(first), start >= 0,
              let count = parts.count == 1 ? 1 : Int(parts[1]), count >= 0, start <= Int.max - count else { return nil }
        let end = start + max(0, count - 1)
        let label = count == 0 ? "—" : count == 1 ? tr("第 %@ 行", String(start)) : tr("第 %@–%@ 行", String(start), String(end))
        return (start, end, label)
    }
}
