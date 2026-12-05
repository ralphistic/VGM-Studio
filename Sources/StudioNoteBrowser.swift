import SwiftUI

/// Native list alternative to selecting precisely on a tiny piano-roll region.
struct StudioNoteBrowser: View {
    struct Row: Identifiable {
        let id: Int
        let title: String
        let detail: String
    }
    let count: Int
    let rowAt: (Int) -> Row
    let choose: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    private let pageSize = 100

    private var shown: Range<Int> {
        let start = min(count, page * pageSize)
        return start..<min(count, start + pageSize)
    }

    var body: some View {
        NavigationStack {
            Group {
                if count == 0 {
                    ContentUnavailableView("No notes in this track", systemImage: "music.note")
                } else {
                    VStack(spacing: 0) {
                        List {
                            ForEach(shown, id: \.self) { index in
                                let row = rowAt(index)
                                Button {
                                    choose(row.id)
                                    dismiss()
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(row.title).foregroundStyle(.primary)
                                        Text(row.detail).font(.subheadline).foregroundStyle(.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("studio.note.row")
                                .accessibilityHint("Selects this note for editing")
                            }
                        }.id(page)
                        if count > pageSize {
                            HStack {
                                Button("Previous") { page -= 1 }.disabled(page == 0)
                                Spacer()
                                Text("\(page + 1) of \((count + pageSize - 1) / pageSize)")
                                    .font(.footnote).foregroundStyle(.secondary)
                                Spacer()
                                Button("Next") { page += 1 }.disabled((page + 1) * pageSize >= count)
                            }.padding()
                        }
                    }
                }
            }
            .navigationTitle("Notes")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.tint(StudioTheme.accent)
    }
}
