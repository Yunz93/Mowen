// SPDX-License-Identifier: MPL-2.0
import Foundation
import CryptoKit

package struct EditWindow: Codable, Equatable {
    package let digest: String
    package let lines: [[Int]]

    package init?(source: String, ranges: String) {
        let count = source.utf8.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } + (source.utf8.last == 10 ? 0 : 1)
        var rows = [[Int]]()
        for part in ranges.replacingOccurrences(of: "，", with: ",").components(separatedBy: ",") {
            let pair = part.components(separatedBy: "-").map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count <= 2, let first = Int(pair[0]), let last = Int(pair.last ?? ""),
                  first > (rows.last?.last ?? 0), first <= last, last <= count, rows.count < 32 else { return nil }
            rows.append([first, last])
        }
        guard !source.isEmpty else { return nil }
        digest = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        lines = rows
    }
}

package extension ProjectRun {
    func previousFile(_ task: Work, options: ProjectOptions) -> String? {
        guard schema == 8, task.spec.op == "write" else { return nil }
        for rev in history.reversed() {
            guard let old = rev.tasks.first(where: { $0.id == task.id }),
                  old.owner == task.owner, old.spec.op == task.spec.op, old.spec.path == task.spec.path,
                  old.spec.source == task.spec.source, Set(old.spec.deps).isSubset(of: task.spec.deps),
                  Set(old.spec.use_skills ?? []).isSubset(of: task.spec.use_skills ?? []) else { return nil }
            if let text = old.result {
                if let allowed = options.materials?[task.id],
                   !Set(rev.materials?[task.id] ?? input.paths).isSubset(of: allowed) { return nil }
                if let candidate = candidates.last(where: { $0.plan == rev.plan }),
                   candidate.files[old.spec.path]?.utf8.elementsEqual(text.utf8) != true { return nil }
                return text
            }
        }
        return nil
    }

    func editableFile(_ task: Work, options: ProjectOptions) -> String? {
        guard schema == 8, task.state != "done", task.spec.op == "write" else { return nil }
        if let source = input.files[task.spec.path] {
            return options.materials?[task.id]?.contains(task.spec.path) == false ? nil : source
        }
        return previousFile(task, options: options)
    }
}
