import SwiftUI

/// 3.0 (#10): what a swipe on a row of the store list can ask for. The
/// row only says what is wanted; the list it sits in shows the sheet or
/// asks the question (`StoreRowActions`), because a sheet hung on a row
/// goes away with the row.
enum StoreRowAction: Identifiable {
    case moveEntry(String)
    case moveFolder(String)
    case deleteFolder(String)

    var id: String {
        switch self {
        case .moveEntry(let name): return "entry:" + name
        case .moveFolder(let path): return "folder:" + path
        case .deleteFolder(let path): return "delete:" + path
        }
    }
}

/// Put on a store list: the move sheets and the delete-folder question
/// for whatever its rows ask through `action`.
struct StoreRowActions: ViewModifier {
    @EnvironmentObject var model: AppModel
    @Binding var action: StoreRowAction?

    /// The pending action when it is one a sheet answers.
    private var moving: Binding<StoreRowAction?> {
        Binding(
            get: {
                if case .deleteFolder = action { return nil }
                return action
            },
            set: { action = $0 }
        )
    }

    private var deletingFolder: String? {
        if case .deleteFolder(let path) = action { return path }
        return nil
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: moving) { item in
                switch item {
                case .moveEntry(let name):
                    MoveEntryView(currentName: name) {}
                case .moveFolder(let path):
                    MoveFolderView(currentPath: path)
                case .deleteFolder:
                    EmptyView()
                }
            }
            .confirmationDialog(
                "Delete folder?",
                isPresented: Binding(
                    get: { deletingFolder != nil },
                    set: { if !$0 { action = nil } }
                ),
                titleVisibility: .visible,
                presenting: deletingFolder
            ) { path in
                Button("Delete", role: .destructive) { model.deleteFolder(path) }
                Button("Cancel", role: .cancel) {}
            } message: { path in
                Text("This deletes the folder \"\(path)\" and every entry in it. This can't be undone.")
            }
    }
}

/// Rename or move a folder: every entry in it moves, one by one, the same
/// way a single entry does.
struct MoveFolderView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let currentPath: String

    @State private var newPath: String
    @State private var error: String?

    init(currentPath: String) {
        self.currentPath = currentPath
        _newPath = State(initialValue: currentPath)
    }

    private var target: String { EntryName.clean(newPath) }

    var body: some View {
        NavigationStack {
            Form {
                Section("New name") {
                    TextField("folder/name", text: $newPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red).font(.footnote) }
                }
            }
            .navigationTitle("Move / rename")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Move") {
                        if model.moveFolder(currentPath, to: target) {
                            dismiss()
                        } else {
                            error = model.lastError
                        }
                    }
                    // Not into itself: that would never end.
                    .disabled(
                        target.isEmpty || target == currentPath || target.hasPrefix(currentPath + "/")
                    )
                }
            }
        }
    }
}

extension AppModel {
    /// Every entry under `path`, hidden ones included, so nothing is left
    /// behind in a folder that is moved or deleted.
    private func names(inFolder path: String) -> [String] {
        entries.map(\.name).filter { $0.hasPrefix(path + "/") }
    }

    /// Delete every entry in a folder. One commit per entry, like deleting
    /// them one by one.
    func deleteFolder(_ path: String) {
        for name in names(inFolder: path) {
            deleteEntry(name)
        }
    }

    /// Move every entry in a folder to the same place under `newPath`.
    /// Stops at the first one that cannot move (the name is taken there,
    /// say) and leaves the rest where they were; `lastError` says why.
    func moveFolder(_ path: String, to newPath: String) -> Bool {
        for name in names(inFolder: path) {
            let rest = name.dropFirst(path.count)
            guard moveEntry(from: name, to: newPath + rest) else { return false }
        }
        return true
    }
}
