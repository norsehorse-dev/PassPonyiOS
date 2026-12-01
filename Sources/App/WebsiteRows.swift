import SwiftUI

/// 3.0: the websites of an entry while it is being edited. An entry holds
/// one `url:` line per website, the repeated-key form pass tools read.
struct WebsiteRow: Identifiable, Equatable {
    let id = UUID()
    var text: String
}

enum Websites {
    /// The key the lines are written under. Matching is exact, as it is in
    /// the entry codec, so a `URL:` line someone typed elsewhere stays an
    /// ordinary field.
    static let key = "url"

    static func rows(_ values: [String]) -> [WebsiteRow] {
        values.map { WebsiteRow(text: $0) }
    }

    /// What gets written: trimmed, no blanks, no repeats, order kept.
    static func cleaned(_ rows: [WebsiteRow]) -> [String] {
        var seen = Set<String>()
        return rows
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// The rows of a "Websites" section: one field per address, a button to
/// remove each, and one to add another. Bound by id, so removing a row
/// never leaves a binding pointing at a position that is gone.
struct WebsiteRowsEditor: View {
    @Binding var rows: [WebsiteRow]

    var body: some View {
        ForEach(rows) { row in
            HStack {
                TextField("url", text: text(row.id))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button(role: .destructive) {
                    rows.removeAll { $0.id == row.id }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove website")
            }
        }
        Button {
            rows.append(WebsiteRow(text: ""))
        } label: {
            Label("Add website", systemImage: "plus")
        }
        .buttonStyle(.borderless)
    }

    private func text(_ id: UUID) -> Binding<String> {
        Binding(
            get: { rows.first { $0.id == id }?.text ?? "" },
            set: { value in
                if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].text = value }
            }
        )
    }
}
