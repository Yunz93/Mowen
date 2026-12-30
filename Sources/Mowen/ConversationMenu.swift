// SPDX-License-Identifier: MPL-2.0
import ChatCore
import SwiftUI

struct ConversationMenu: View {
    enum Action: Hashable {
        case activity, pin, rename, branches, export, compact, newChat, turns, checkpoints
        case standalone, inProject, parent, returnResult, delegate, models, settings, theme, delete
    }

    struct Item: Identifiable {
        let id: Action
        let title, symbol: String
        let disabled: Bool

        init(_ id: Action, _ title: String, _ symbol: String, disabled: Bool = false) {
            self.id = id
            self.title = title
            self.symbol = symbol
            self.disabled = disabled
        }
    }

    let chat: Conversation
    let compact, running, hasParent, dark: Bool
    let perform: (Action) -> Void
    @Environment(\.inkPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var hovered: Action?
    @FocusState private var focus: Action?

    private let activity = Item(.activity, tr("任务用量"), "chart.bar.fill")

    var shortcuts: [Item] {
        var items = [
            Item(.pin, chat.pinned ? tr("取消置顶") : tr("置顶对话"), chat.pinned ? "pin.slash" : "pin"),
            Item(.rename, tr("重命名"), "pencil")
        ]
        if !chat.isEmptyComposer && chat.group == nil { items.append(Item(.branches, tr("分支"), "arrow.triangle.branch")) }
        if chat.hasCompletedReply { items.append(Item(.export, tr("导出"), "square.and.arrow.up")) }
        return items
    }

    var commands: [Item] {
        var items: [Item] = []
        if chat.hasCompletedReply {
            items.append(Item(.compact, tr("压缩上下文"), "arrow.down.right.and.arrow.up.left", disabled: running))
        }
        if compact { items.append(Item(.newChat, tr("新对话"), "square.and.pencil")) }
        if chat.group != nil { return items }
        if chat.project != nil {
            items.append(Item(.turns, tr("按轮查看变更"), "clock.arrow.circlepath"))
            items.append(Item(.checkpoints, tr("任务检查点"), "flag"))
            items.append(Item(.standalone, tr("新建独立对话"), "plus.bubble"))
        } else if chat.workspace != nil {
            items.append(Item(.inProject, tr("在此项目中新建对话"), "folder.badge.plus"))
        }
        if chat.supervisor == nil {
            items.append(Item(.delegate, tr("启动只读子任务"), "person.badge.plus",
                              disabled: chat.policy == .disabled || chat.mode == .chat))
        } else if hasParent {
            items.append(Item(.parent, tr("返回主对话"), "arrow.uturn.backward"))
            items.append(Item(.returnResult, tr("将结果带回主对话"), "arrow.up.forward.square", disabled: running))
        }
        return items
    }

    var footer: [Item] {
        var items = [
            Item(.models, tr("连接模型"), "link", disabled: running),
            Item(.settings, tr("设置"), "gearshape")
        ]
        if !compact { items.append(Item(.theme, dark ? tr("切换为浅色") : tr("切换为深色"), dark ? "sun.max" : "moon")) }
        items.append(Item(.delete, tr("删除对话"), "trash"))
        return items
    }

    var body: some View {
        let quick = shortcuts, rows = commands, bottom = footer
        VStack(spacing: 0) {
            control(activity) {
                MenuUsage(usage: chat.usage, meter: chat.meter ?? [], compact: compact)
            }
            HStack(spacing: 2) {
                ForEach(quick) { item in
                    control(item) {
                        MenuShortcutLabel(title: item.title, symbol: item.symbol, compact: compact,
                                          highlighted: item.id == .pin && chat.pinned)
                    }
                }
            }.padding(.vertical, 5)
            if !rows.isEmpty {
                MenuRule()
                VStack(spacing: 0) {
                    ForEach(rows) { item in
                        control(item) {
                            HStack(spacing: 10) {
                                Image(systemName: item.symbol).frame(width: 17).foregroundStyle(palette.muted)
                                Text(verbatim: item.title)
                                Spacer(minLength: 0)
                                if item.id == .compact, let usage = chat.usage {
                                    Text(tr("已压缩 %@ 次", String(usage.compactions)))
                                        .font(.caption).foregroundStyle(palette.muted)
                                }
                            }.padding(.horizontal, 10).frame(height: compact ? 29 : 32)
                        }
                    }
                }.padding(.vertical, 5)
            }
            MenuRule()
            HStack(spacing: 2) {
                ForEach(bottom) { item in
                    if item.id == .theme || (compact && item.id == .delete) { Spacer(minLength: 0) }
                    if item.id == .theme || item.id == .delete {
                        if item.id == .delete { palette.ink.opacity(0.12).frame(width: 1, height: 14).padding(.horizontal, 3) }
                        control(item) {
                            Image(systemName: item.symbol).frame(width: 30, height: 30)
                                .foregroundStyle(item.id == .delete ? Color.red : palette.muted)
                        }.help(item.title)
                    } else {
                        control(item) {
                            Label(item.title, systemImage: item.symbol).labelStyle(.titleAndIcon)
                                .padding(.horizontal, 8).frame(height: 30)
                        }
                    }
                }
            }.font(.system(size: 12)).padding(.top, 5)
        }
        .font(.system(size: compact ? 12 : 13))
        .foregroundStyle(palette.ink)
        .frame(width: compact ? 274 : 304)
        .inkMenuSurface(palette)
        .onExitCommand { dismiss() }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return]) { key in
            guard key.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
            let order = ([activity] + quick + rows + bottom).filter { !$0.disabled }.map(\.id)
            guard let focus, let index = order.firstIndex(of: focus) else {
                self.focus = order.first
                return .handled
            }
            hovered = nil
            if key.key == .return { perform(focus) }
            else {
                let step = key.key == .upArrow || key.key == .leftArrow ? -1 : 1
                if order.indices.contains(index + step) { self.focus = order[index + step] }
            }
            return .handled
        }
    }

    private func control<Content: View>(_ item: Item, @ViewBuilder label: () -> Content) -> some View {
        Button(role: item.id == .delete ? .destructive : nil) { perform(item.id) } label: {
            label()
                .inkRow(selected: !item.disabled && (hovered ?? focus) == item.id)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable().focused($focus, equals: item.id).focusEffectDisabled()
        .accessibilityLabel(item.title)
        .onHover { inside in
            if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
        }
        .disabled(item.disabled)
    }
}

struct MenuUsage: View {
    let usage: SessionUsage?
    let meter: [ModelUsage]
    let compact: Bool
    @Environment(\.inkPalette) private var palette

    static func fraction(_ usage: SessionUsage) -> Double? {
        guard let used = usage.context, used >= 0, usage.window > 0 else { return nil }
        return min(1, Double(used) / Double(usage.window))
    }

    var body: some View {
        let costs = ModelUsage.estimatedCosts(meter)
        VStack(spacing: compact ? 9 : 11) {
            HStack(spacing: 8) {
                Image(systemName: "chart.bar.fill").foregroundStyle(palette.accent)
                Text(tr("任务用量")).font(.inkTitle(13))
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.muted)
            }
            if usage != nil || !costs.isEmpty {
                HStack(alignment: .bottom, spacing: 6) {
                    if let usage {
                        metric(tr("累计 MToken"), UsageFormat.shortNumber(Double(usage.tokens) / 1_000_000))
                            .help(ModelUsage.millions(usage.tokens) + " MToken")
                        separator
                        metric(tr("工具调用"), usage.calls.formatted())
                    }
                    if !costs.isEmpty {
                        if usage != nil { separator }
                        metric(tr("API 等值"), costs.map { $0.currency + " " + UsageFormat.shortNumber($0.amount, money: true) }.joined(separator: "\n"))
                            .help(tr("API 等值估算 · %@", ModelUsage.estimates(meter).joined(separator: " · ")))
                    }
                }
            }
            if let usage, let context = usage.context, let fraction = Self.fraction(usage) {
                HStack(spacing: 8) {
                    Text(tr("上下文"))
                    GeometryReader { proxy in
                        Capsule().fill(palette.ink.opacity(0.10))
                            .overlay(alignment: .leading) {
                                Capsule().fill(palette.accent).frame(width: proxy.size.width * fraction)
                            }
                    }.frame(height: 4)
                    Text(fraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                }.font(.system(size: 11)).foregroundStyle(palette.muted)
                .help(tr("上下文 %@ / %@ MToken", ModelUsage.millions(context), ModelUsage.millions(usage.window)))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, compact ? 9 : 12)
        .background(palette.ink.opacity(palette.dark ? 0.06 : 0.035), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityValue(details)
    }

    private var details: String {
        var lines: [String] = []
        if let usage {
            lines.append(tr("累计 %@ MToken · 工具 %@ 次", ModelUsage.millions(usage.tokens), String(usage.calls)))
            if let context = usage.context {
                lines.append(tr("上下文 %@ / %@ MToken", ModelUsage.millions(context), ModelUsage.millions(usage.window)))
            }
            lines.append(tr("已压缩 %@ 次", String(usage.compactions)))
        }
        if let cost = ModelUsage.equivalent(meter) { lines.append(tr("API 等值估算 · %@", cost)) }
        return lines.joined(separator: "\n")
    }

    private var separator: some View { palette.ink.opacity(0.12).frame(width: 0.5, height: 25).padding(.bottom, 3) }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Text(verbatim: value).font(.inkTitle(compact ? 14 : 15)).monospacedDigit()
                .lineLimit(value.contains("\n") ? 2 : 1).minimumScaleFactor(0.72)
                .multilineTextAlignment(.center)
            Text(verbatim: title).font(.system(size: 11)).foregroundStyle(palette.muted).lineLimit(1).minimumScaleFactor(0.85)
        }.frame(maxWidth: .infinity)
    }
}
