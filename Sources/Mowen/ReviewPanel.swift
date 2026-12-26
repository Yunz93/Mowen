import SwiftUI
import ChatCore

@MainActor
final class ReviewSession: ObservableObject {
    @Published var notes: [ReviewNote] = []
    @Published var viewed = Set<String>()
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
                        IconControl(symbol: "xmark", title: "移除评论", size: 22) {
                            review.notes.removeAll { $0.id == note.id }
                        }
                    }
                }
                Button("将 \(review.notes.count) 条评论加入对话") {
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
        VStack(alignment: .leading, spacing: 12) {
            Text(note.location).font(.headline).lineLimit(2)
            Text(verbatim: note.quote).font(.system(.callout, design: .monospaced))
                .lineLimit(4).foregroundStyle(palette.muted)
            TextField("添加审查意见…", text: $note.body, axis: .vertical)
                .lineLimit(3...7).inkField()
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("添加评论") { save(note); dismiss() }
                    .disabled(note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 390).background(palette.canvas)
    }
}
