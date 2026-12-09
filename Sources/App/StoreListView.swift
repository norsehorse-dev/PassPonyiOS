import SwiftUI

/// Navigation targets: a folder level or a concrete entry.
enum BrowseTarget: Hashable {
    case folder(String) // full prefix path, no trailing slash
    case entry(String)  // full entry name
}

struct StoreListView: View {
    @EnvironmentObject var model: AppModel
    @State private var showingAdd = false
    @State private var showingSync = false
    @State private var showingAuthenticatorImport = false
    @State private var showingBackup = false
    @State private var showingReceive = false
    @State private var pickingFolder = false
    /// 3.0 (#10): what a swiped row asked for.
    @State private var rowAction: StoreRowAction?

    var body: some View {
        List {
            // 2.0: PassPony generates an age identity on first run, and git
            // sync never carries it, so say so until it is backed up.
            if !KeyBackupState.backedUp, model.format == .passage, AgeIdentityStore.hasIdentities {
                Section {
                    Button {
                        showingBackup = true
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Your key isn't backed up")
                                    .foregroundStyle(.primary)
                                Text("If you lose this phone, your passage entries can't be read without it. Tap to back it up.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            if let status = model.syncStatus, status.ahead > 0 {
                Section {
                    Label(
                        "\(Int(status.ahead)) unpushed changes",
                        systemImage: "arrow.up.circle"
                    )
                    .foregroundStyle(.orange)
                }
            }
            if model.searchText.isEmpty {
                FolderLevelSections(prefix: "", action: $rowAction)
            } else {
                searchResults
            }
        }
        // Re-key on language change so the visible rows re-resolve without
        // remounting the sheets attached further down this chain.
        .id(model.language)
        .modifier(StoreRowActions(action: $rowAction))
        .navigationTitle("PassPony")
        .navigationDestination(for: BrowseTarget.self) { target in
            switch target {
            case .folder(let path):
                FolderView(path: path)
            case .entry(let name):
                EntryDetailView(name: name)
            }
        }
        .searchable(text: $model.searchText, prompt: "Search all entries")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    showingSync = true
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .accessibilityIdentifier("syncButton")
            }
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    model.showingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityIdentifier("settingsButton")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAdd = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityIdentifier("addButton")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    // 3.0: nothing watches a folder store; this looks again.
                    if model.folderName != nil {
                        Button {
                            Task { await model.reloadFolderStore() }
                        } label: {
                            Label("Reload from folder", systemImage: "arrow.clockwise")
                        }
                    }
                    Button {
                        showingAuthenticatorImport = true
                    } label: {
                        Label("Import from Authenticator", systemImage: "qrcode")
                    }
                    // 3.0: someone is about to share an entry with this phone.
                    Button {
                        showingReceive = true
                    } label: {
                        Label("Receive an entry", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        showingBackup = true
                    } label: {
                        Label("Back up keys", systemImage: "externaldrive")
                    }
                    .accessibilityIdentifier("backupKeysButton")
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityIdentifier("moreMenu")
            }
        }
        .sheet(isPresented: $showingAdd) {
            AddEntryView()
        }
        .sheet(isPresented: $showingSync) {
            SyncView()
        }
        .sheet(isPresented: $showingAuthenticatorImport) {
            AuthenticatorImportView()
        }
        .sheet(isPresented: $showingReceive) {
            ReceiveEntryView()
        }
        .sheet(isPresented: $showingBackup) {
            NavigationStack {
                BackupView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingBackup = false }
                                .accessibilityIdentifier("backupDoneButton")
                        }
                    }
            }
        }
        .sheet(isPresented: $model.showingSettings) {
            SettingsView()
        }
        .storeFolderPicker(isPresented: $pickingFolder) { _ in }
        .modifier(FolderDeviceKeyPrompt(
            active: model.folderName != nil && !showingSync && !model.showingSettings
        ))
        .overlay {
            if model.folderLost {
                // 3.0: never another store's entries in its place.
                ContentUnavailableView {
                    Label("The store's folder can't be reached", systemImage: "folder.badge.questionmark")
                } description: {
                    Text("It was moved or deleted, or PassPony's access to it was taken away. If the folder still exists, your entries are still in it.")
                } actions: {
                    Button("Pick the folder again") { pickingFolder = true }
                        .buttonStyle(.borderedProminent)
                    Button("Switch to PassPony's storage") { model.useAppStorage() }
                }
                .background(Color(.systemGroupedBackground))
            } else if model.visibleEntries.isEmpty {
                if model.searchText.isEmpty {
                    ContentUnavailableView(
                        "No entries",
                        systemImage: "key",
                        description: Text("Add an entry, or clone your store in Sync.")
                    )
                } else {
                    // The platform's own no-results view, which names the
                    // search term.
                    ContentUnavailableView.search(text: model.searchText)
                }
            }
        }
    }

    /// Global flat results while searching.
    private var searchResults: some View {
        Section("Results") {
            ForEach(model.visibleEntries, id: \.name) { entry in
                EntryLink(name: entry.name) {
                    EntryRow(name: entry.name, showFolder: true)
                }
            }
            .onDelete { indexSet in
                for index in indexSet {
                    model.deleteEntry(model.visibleEntries[index].name)
                }
            }
        }
    }
}

/// One drilled-in folder level.
struct FolderView: View {
    @EnvironmentObject var model: AppModel
    let path: String
    /// 3.0 (#10): a new entry straight into the folder on screen.
    @State private var showingAdd = false
    @State private var rowAction: StoreRowAction?

    var body: some View {
        List {
            FolderLevelSections(prefix: path + "/", action: $rowAction)
        }
        .modifier(StoreRowActions(action: $rowAction))
        .navigationTitle(path.components(separatedBy: "/").last ?? path)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAdd = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New entry in this folder")
            }
        }
        .sheet(isPresented: $showingAdd) {
            AddEntryView(folder: path)
        }
    }
}

/// Subfolders and direct entries at one level of the tree, from the flat
/// index — folders first, then entries, both sorted, mirroring `pass ls`.
struct FolderLevelSections: View {
    @EnvironmentObject var model: AppModel
    let prefix: String
    /// 3.0 (#10): where a swiped row says what it wants; the list shows it.
    @Binding var action: StoreRowAction?

    var body: some View {
        let level = computeLevel()
        if !level.folders.isEmpty {
            Section {
                ForEach(level.folders, id: \.self) { folder in
                    NavigationLink(value: BrowseTarget.folder(prefix + folder)) {
                        HStack {
                            Image(systemName: "folder")
                                .foregroundStyle(.secondary)
                                .frame(width: 22)
                            Text(folder)
                            Spacer()
                            Text("\(count(inFolder: folder))")
                                .foregroundStyle(.secondary)
                                .font(.footnote)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        // Asks first, so not a destructive-role button:
                        // that one animates the row away before the answer.
                        Button {
                            action = .deleteFolder(prefix + folder)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .tint(.red)
                        Button {
                            action = .moveFolder(prefix + folder)
                        } label: {
                            Label("Move / rename", systemImage: "folder")
                        }
                    }
                }
            }
        }
        if !level.entries.isEmpty {
            Section {
                ForEach(level.entries, id: \.self) { leaf in
                    EntryLink(name: prefix + leaf) {
                        EntryRow(name: prefix + leaf, showFolder: false)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            model.deleteEntry(prefix + leaf)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            action = .moveEntry(prefix + leaf)
                        } label: {
                            Label("Move / rename", systemImage: "folder")
                        }
                    }
                }
            }
        }
    }

    private func computeLevel() -> (folders: [String], entries: [String]) {
        var folders = Set<String>()
        var entries: [String] = []
        for entry in model.visibleEntries where entry.name.hasPrefix(prefix) {
            let rest = entry.name.dropFirst(prefix.count)
            if let slash = rest.firstIndex(of: "/") {
                folders.insert(String(rest[..<slash]))
            } else {
                entries.append(String(rest))
            }
        }
        return (folders.sorted(), entries.sorted())
    }

    private func count(inFolder folder: String) -> Int {
        let folderPrefix = prefix + folder + "/"
        return model.visibleEntries.filter { $0.name.hasPrefix(folderPrefix) }.count
    }
}

struct EntryRow: View {
    let name: String
    var showFolder = true

    var body: some View {
        HStack {
            Image(systemName: "key.fill")
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading) {
                Text(name.components(separatedBy: "/").last ?? name)
                // 3.0: a copy a sync tool made when two devices disagreed.
                if conflictOf(name: name) != nil {
                    Text("Sync conflict")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if showFolder {
                    let folder = name.components(separatedBy: "/").dropLast().joined(separator: "/")
                    if !folder.isEmpty {
                        Text(folder)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
