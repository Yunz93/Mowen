// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct ConversationBranches: View {
    let store: ChatStore
    let compact: Bool
    let close: () -> Void
    @Environment(\.inkPalette) private var palette
    @State private var folded = Set<UUID>()

    var body: some View {
        let current = store.library.current
        let branches = ConversationBranch.family(in: store.library, collapsed: folded)
        let turns = ConversationTurn.history(current, running: store.running(current.id)).filter(\.completed)
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: tr("对话分支"), symbol: "arrow.triangle.branch", compact: compact) {
                IconControl(symbol: "xmark", title: tr("关闭"), action: close).keyboardShortcut(.cancelAction)
            }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(branches) { item in
                            branch(item, active: item.id == current.id).id(item.id)
                        }
                    }
                }
                .onAppear { scroll.scrollTo(current.id, anchor: .center) }
            }
            .frame(height: min(compact ? 165 : 260, CGFloat(branches.count) * 52))
            InkRule()
            Text(tr("从当前对话创建分支")).font(.inkTitle(13))
            Text(current.workspace == nil ? tr("分支会保留所选轮次及之前的消息。") :
                    tr("分支复用当前工作目录，不回退文件。需要隔离时请新建工作树。"))
                .font(.caption).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
            if turns.isEmpty {
                Text(tr("暂无已完成的回复。")).font(.callout).foregroundStyle(palette.muted)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(turns) { turn in
                            Button {
                                guard current.id == store.library.selected else { return }
                                close()
                                store.fork(turn.id)
                            } label: {
                                HStack {
                                    Text(tr("第 %@ 轮", String(turn.number))).font(.caption).foregroundStyle(palette.muted)
                                    Text(verbatim: turn.prompt).lineLimit(1)
                                    Spacer(minLength: 0)
                                    Image(systemName: "arrow.triangle.branch").foregroundStyle(palette.accent)
                                }.padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
                            }.buttonStyle(.plain).navigationHighlight().help(tr("从这里创建分支"))
                        }
                    }
                }.frame(height: min(compact ? 100 : 170, CGFloat(turns.count) * 34))
            }
        }
        .padding(InkLayout.panelInset(compact))
        .frame(width: compact ? ChatLayout.compactWidth : ChatLayout.panelWidth)
    }

    private func branch(_ item: ConversationBranch, active: Bool) -> some View {
        HStack(spacing: 4) {
            if item.depth > 0 {
                Image(systemName: "arrow.turn.down.right").font(.caption).foregroundStyle(palette.muted)
                    .padding(.leading, CGFloat(min(item.depth - 1, compact ? 4 : 9)) * 16)
            }
            if item.hasChildren {
                IconControl(symbol: folded.contains(item.id) ? "chevron.right" : "chevron.down",
                            title: folded.contains(item.id) ? tr("展开分支") : tr("收起分支"), size: 24) {
                    if !folded.insert(item.id).inserted { folded.remove(item.id) }
                }
            } else {
                Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(palette.muted).frame(width: 24)
            }
            Button {
                close()
                if !active { store.select(item.id) }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: item.title).fontWeight(active ? .semibold : .regular).lineLimit(1)
                        HStack(spacing: 6) {
                            if item.missingParent { Text(tr("原对话已删除")) }
                            else if let turn = item.forkTurn { Text(tr("分叉于第 %@ 轮", String(turn))) }
                            Text(tr("共 %@ 轮", String(item.turns)))
                        }.lineLimit(1).font(.caption).foregroundStyle(palette.muted)
                    }
                    Spacer(minLength: 0)
                    if active { Image(systemName: "checkmark").foregroundStyle(palette.accent) }
                }.padding(.trailing, 10).frame(height: 48).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .frame(height: 52)
        .background(active ? palette.accent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 9))
    }
}
