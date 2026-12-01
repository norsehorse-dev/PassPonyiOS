import SwiftUI

// iPad and other wide windows (3.0): the list on the left, the chosen entry
// on the right. A narrow window (iPhone, or an iPad app squeezed beside
// another) keeps the single stack in RootView, where tapping an entry
// pushes it.
//
// The list does not know which layout it is in. Its entry rows are
// `EntryLink`s, which push when there is no selection in the environment
// and select when there is one.

private struct EntrySelectionKey: EnvironmentKey {
    static let defaultValue: Binding<String?>? = nil
}

extension EnvironmentValues {
    /// Set by the wide layout. When present, tapping an entry row shows the
    /// entry beside the list.
    var entrySelection: Binding<String?>? {
        get { self[EntrySelectionKey.self] }
        set { self[EntrySelectionKey.self] = newValue }
    }
}

/// A row that opens an entry: pushed in a narrow window, shown beside the
/// list in a wide one.
struct EntryLink<Label: View>: View {
    let name: String
    @ViewBuilder let label: () -> Label
    @Environment(\.entrySelection) private var selection

    var body: some View {
        if let selection {
            Button {
                selection.wrappedValue = name
            } label: {
                HStack {
                    label()
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(
                selection.wrappedValue == name ? Color.accentColor.opacity(0.18) : nil
            )
        } else {
            NavigationLink(value: BrowseTarget.entry(name)) {
                label()
            }
        }
    }
}

struct WideStoreView: View {
    /// The narrowest window that gets two columns: the list's 380 points
    /// and at least 320 for the entry. Anything slimmer keeps the single
    /// stack, where an entry has the whole width.
    static let minimumWidth: CGFloat = 700

    @EnvironmentObject var model: AppModel
    @State private var selection: String?

    var body: some View {
        HStack(spacing: 0) {
            NavigationStack {
                StoreListView()
            }
            .environment(\.entrySelection, $selection)
            .frame(width: 380)

            Divider()
                .ignoresSafeArea()

            NavigationStack {
                if let name = selection {
                    // A new identity per entry, so the screen's own state
                    // (revealed password, shown code) never carries over.
                    EntryDetailView(name: name)
                        .id(name)
                } else {
                    ContentUnavailableView(
                        "No entry selected",
                        systemImage: "key",
                        description: Text("Choose an entry from the list.")
                    )
                }
            }
            .frame(maxWidth: .infinity)
        }
        // The entry on the right was deleted, moved, or belongs to a store
        // that is no longer the open one. The search text does not count:
        // this is every entry, not the filtered list.
        .onChange(of: model.entries.map(\.name)) { _, names in
            if let name = selection, !names.contains(name) {
                selection = nil
            }
        }
    }
}
