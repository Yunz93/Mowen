// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import ChatCore

@MainActor
final class ReviewSession: ObservableObject {
    @Published var notes: [ReviewNote] = []
    @Published var viewed = Set<String>()
    @Published var message = ""
    @Published var expanded: GitChange?
    @Published var busy = false
    @Published var error: String?
    @Published private(set) var summary: GitSummary?
    @Published private(set) var diffVersion = UUID()
    @Published private(set) var loaded = false

    func update(_ next: GitSummary?) {
        if summary != next {
            if let path = expanded?.path { expanded = next?.changes.first { $0.path == path } }
            viewed.removeAll()
            diffVersion = UUID()
        }
        summary = next
        loaded = true
    }
}

struct ReviewPanel: View {
    @ObservedObject var review: ReviewSession
    let insert: (String) -> Void
    @Environment(\.inkPalette) private var palette

    var body: some View {
        if !review.notes.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(review.notes) { note in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(note.location).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(palette.muted)
                            Text(verbatim: note.body).lineLimit(3)
                        }
                        Spacer()
                        IconControl(symbol: "xmark", title: tr("移除评论"), size: 22) {
                            review.notes.removeAll { $0.id == note.id }
                        }
                    }
                }
                Button(tr("将 %@ 条评论加入对话", String(review.notes.count))) {
                    insert(ReviewNote.batch(review.notes))
                    review.notes = []
                }.buttonStyle(.link)
            }.padding(12).inkSurface()
        }
    }
}

struct ReviewEditor: View {
    @State var note: ReviewNote
    let save: (ReviewNote) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.inkPalette) private var palette

    var body: some View {
        ActionDialog(title: tr("添加审查意见"), symbol: "text.bubble", confirm: tr("添加评论"),
                     enabled: !note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                     defaultAction: true, action: { save(note); dismiss() }) {
            Text(verbatim: note.location).font(.inkTitle(13)).lineLimit(2)
            Text(verbatim: note.quote).font(.inkCode(12)).lineLimit(4).foregroundStyle(palette.muted)
            TextField(tr("添加审查意见…"), text: $note.body, axis: .vertical)
                .lineLimit(3...7).inkField()
        }
    }
}
