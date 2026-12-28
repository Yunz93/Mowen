// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct TurnHistory: View {
    let chat: Conversation
    let folder: URL
    let root: URL
    let compact: Bool
    let running: Bool
    let busy: Bool
    let close: () -> Void
    @Environment(\.inkPalette) private var palette
    @State private var turns: [ConversationTurn]?
    @State private var selected: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: tr("按轮查看变更"), symbol: "clock.arrow.circlepath", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭"), action: close).keyboardShortcut(.cancelAction)
            }
            if let turns {
                if let turn = turns.first(where: { $0.id == selected }) ?? turns.first {
                    InkChoice(title: tr("选择轮次"), selection: Binding(get: { turn.id }, set: { selected = $0 }),
                              options: turns.map(\.id), compact: compact, showsMenuTitle: false) { id in
                        guard let item = turns.first(where: { $0.id == id }) else { return "" }
                        return tr("第 %@ 轮", String(item.number)) + " · " + item.prompt
                    }
                    ScrollView {
                        TurnChanges(folder: folder, root: root, reply: turn.id, compact: compact, busy: busy)
                            .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                    }.id(turn.id).frame(maxHeight: compact ? 230 : 320).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(tr("当前对话还没有文件变化记录。开启任务检查点后，可逐个对比和恢复后续轮次的文件。"))
                        .font(.callout).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
                }
            } else { ProgressView().controlSize(.small) }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : 544)
        .task(id: running) {
            let all = ConversationTurn.history(chat, running: running)
            let directory = folder
            let available = await Task.detached(priority: .utility) {
                Self.recordedTurns(all, in: directory)
            }.value
            if !Task.isCancelled { turns = available }
        }
        .onReceive(NotificationCenter.default.publisher(for: .reportsCleared)) { event in
            if event.object as? URL == folder { turns = [] }
        }
    }

    nonisolated static func recordedTurns(_ turns: [ConversationTurn], in directory: URL) -> [ConversationTurn] {
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
        return turns.filter { names.contains($0.id.uuidString.lowercased() + ".json") }
    }
}

struct TurnComparison: View {
    let item: TurnReport.Change
    let compact: Bool
    let close: () -> Void
    @StateObject private var review = ReviewSession()
    @State private var diff: GitDiff?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: tr("本轮前后对比"), symbol: "rectangle.split.2x1", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭"), action: close).keyboardShortcut(.cancelAction)
            }
            Text(verbatim: item.path).font(.callout).lineLimit(1).truncationMode(.middle).help(item.path)
            if let diff {
                SplitDiff(diff: diff, large: !compact, path: item.path, review: review, readOnly: true)
                    .frame(height: compact ? 240 : 380)
            } else if let failure { Text(failure).foregroundStyle(.red) }
            else { ProgressView().controlSize(.small) }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : min(860, (NSScreen.main?.visibleFrame.width ?? 1100) * 0.86))
        .task(id: item.id) {
            let value = item
            do { diff = try await Task.detached(priority: .userInitiated) { try value.comparison() }.value }
            catch { failure = error.localizedDescription }
        }
    }
}
