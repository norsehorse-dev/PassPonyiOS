import SwiftUI

/// 3.0: pick which logins of another password manager's export become
/// entries, which parts of them come in, under what names, and what
/// happens to a name that is taken. The choices are remembered for the
/// next import. Nothing is written until Import. The batch holds secrets,
/// so it lives only in this view's state and its owner's.
struct CredentialImportView: View {
    @EnvironmentObject var model: AppModel
    let batch: ExchangeBatch
    var onClose: () -> Void

    private struct Row: Identifiable {
        let login: ExchangeLogin
        var name: String
        var selected = true
        var id: UUID { login.id }
    }

    @AppStorage("passpony.import.passwords") private var wantPasswords = true
    @AppStorage("passpony.import.codes") private var wantCodes = true
    @AppStorage("passpony.import.notes") private var wantNotes = true
    @AppStorage("passpony.import.passkeys") private var wantPasskeys = true
    @AppStorage("passpony.import.onExisting") private var onExistingRaw = ImportConflict.skip.rawValue

    @State private var rows: [Row] = []
    @State private var message: String?
    @State private var loaded = false
    @State private var working = false
    @State private var done = 0
    @State private var total = 0
    /// What the last import did, shown once in an alert (#10).
    @State private var finished: String?

    private var kinds: ExchangeKinds {
        ExchangeKinds(passwords: wantPasswords, codes: wantCodes, notes: wantNotes, passkeys: wantPasskeys)
    }

    private var onExisting: ImportConflict {
        ImportConflict(rawValue: onExistingRaw) ?? .skip
    }

    private var choicesAreDefault: Bool {
        kinds == ExchangeKinds() && onExisting == .skip
    }

    var body: some View {
        let kinds = self.kinds
        // Rows the kinds leave something of. The first selected one to use
        // a name keeps it; later ones are told. Worked out once per pass.
        let shown = rows.filter { $0.login.content(kinds) != nil }
        let owners = nameOwners(shown)
        let ready = shown.filter { isReady($0, owners: owners) }
        NavigationStack {
            Form {
                Section {
                    Toggle("Passwords", isOn: $wantPasswords)
                    Toggle("One-time codes", isOn: $wantCodes)
                    Toggle("Passkeys", isOn: $wantPasskeys)
                    Toggle("Notes", isOn: $wantNotes)
                } header: {
                    Text("What to import")
                } footer: {
                    Text("Passwords come with their user name and address. A login needs a password, a one-time code or a passkey to become an entry.")
                }

                Section {
                    Picker("If an entry already exists", selection: $onExistingRaw) {
                        Text("Leave it").tag(ImportConflict.skip.rawValue)
                        Text("Replace it").tag(ImportConflict.replace.rawValue)
                        Text("Merge").tag(ImportConflict.merge.rawValue)
                    }
                    if !choicesAreDefault {
                        Button("Reset these choices") {
                            wantPasswords = true
                            wantCodes = true
                            wantNotes = true
                            wantPasskeys = true
                            onExistingRaw = ImportConflict.skip.rawValue
                        }
                    }
                } footer: {
                    switch onExisting {
                    case .skip:
                        Text("An entry with the same name is left as it is.")
                    case .replace:
                        Text("An entry with the same name is replaced by the imported login. Everything else it held is lost, passkeys included.")
                    case .merge:
                        Text("An entry with the same name keeps what it holds, and the parts chosen above are updated from the imported login.")
                    }
                }

                Section {
                    if shown.isEmpty, message == nil {
                        Text("Nothing in this export can be imported.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(rows) { row in
                        if row.login.content(kinds) != nil {
                            VStack(alignment: .leading, spacing: 4) {
                                Toggle(isOn: selected(row.id)) {
                                    HStack(spacing: 6) {
                                        Text(verbatim: describe(row.login))
                                        if kinds.codes, row.login.otpauth != nil {
                                            Image(systemName: "timer")
                                                .foregroundStyle(.secondary)
                                                .accessibilityLabel(Text("One-time code"))
                                        }
                                        if kinds.passkeys, !row.login.passkeys.isEmpty {
                                            Image(systemName: "person.badge.key")
                                                .foregroundStyle(.secondary)
                                                .accessibilityLabel(Text("Passkey"))
                                        }
                                    }
                                }
                                TextField("Entry name", text: name(row.id))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .disabled(!row.selected)
                                if row.selected {
                                    if let problem = problem(for: row, owners: owners) {
                                        Text(problem).font(.footnote).foregroundStyle(.red)
                                    } else if model.hasEntry(cleaned(row.name)) {
                                        Text(existingNote).font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    if !shown.isEmpty { Text("Logins") }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("From \(batch.source). Each login you pick becomes its own entry.")
                        if batch.leftOut > 0 {
                            Text("\(batch.leftOut) items have no password, one-time code or passkey and are left out.")
                        }
                        if batch.unusablePasskeys > 0 {
                            Text("\(batch.unusablePasskeys) passkeys use a kind of key PassPony cannot sign in with and are left out.")
                        }
                    }
                }

                if working {
                    Section { Text("Saving \(done) of \(total)").font(.footnote) }
                } else if let message {
                    Section { Text(message).font(.footnote) }
                }
            }
            .disabled(working)
            .navigationTitle("Import logins")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { onClose() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button(L("Import \(ready.count) entries")) { importRows(ready) }
                            .disabled(ready.isEmpty)
                    }
                }
            }
        }
        .interactiveDismissDisabled()
        .alert(
            "Import finished",
            isPresented: Binding(get: { finished != nil }, set: { if !$0 { finished = nil } })
        ) {
            Button("OK") {
                finished = nil
                // Nothing left to import: back to the store, which now
                // lists what came in.
                if rows.isEmpty { onClose() }
            }
        } message: {
            Text(verbatim: finished ?? "")
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            rows = suggestedRows()
        }
    }

    // Bindings by id, not by position: rows leave the list when they are
    // imported, and a binding to a position that is gone crashes.
    private func selected(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { rows.first { $0.id == id }?.selected ?? false },
            set: { value in
                if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].selected = value }
            }
        )
    }

    private func name(_ id: UUID) -> Binding<String> {
        Binding(
            get: { rows.first { $0.id == id }?.name ?? "" },
            set: { value in
                if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].name = value }
            }
        )
    }

    private var existingNote: String {
        switch onExisting {
        case .skip: return L("An entry with this name already exists. It will be left as it is.")
        case .replace: return L("An entry with this name already exists. It will be replaced.")
        case .merge: return L("An entry with this name already exists. It will be merged.")
        }
    }

    private func describe(_ login: ExchangeLogin) -> String {
        [login.title, login.username].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func cleaned(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// Site or title as the name; where two logins share it, the user
    /// name is added as pass users do, `site/user`. The same export gives
    /// the same names every time, which is what lets a later import find
    /// the entries an earlier one made.
    private func suggestedRows() -> [Row] {
        let bases = batch.logins.map { ExchangeText.suggestedName(title: $0.title, url: $0.url) }
        var counts: [String: Int] = [:]
        for base in bases { counts[base, default: 0] += 1 }
        return zip(batch.logins, bases).map { login, base in
            let shared = (counts[base] ?? 0) > 1 && !login.username.isEmpty
            let user = login.username.replacingOccurrences(of: "/", with: "-")
            return Row(login: login, name: shared ? "\(base)/\(user)" : base)
        }
    }

    private func nameOwners(_ shown: [Row]) -> [String: UUID] {
        var owners: [String: UUID] = [:]
        for row in shown where row.selected {
            let name = cleaned(row.name)
            if owners[name] == nil { owners[name] = row.id }
        }
        return owners
    }

    private func problem(for row: Row, owners: [String: UUID]) -> String? {
        let name = cleaned(row.name)
        if name.isEmpty { return L("Give this entry a name.") }
        if owners[name] != row.id { return L("Another account here has the same name.") }
        return nil
    }

    /// Selected, named, and with something to do: a new name, or a taken
    /// one that is not being left alone.
    private func isReady(_ row: Row, owners: [String: UUID]) -> Bool {
        guard row.selected, problem(for: row, owners: owners) == nil else { return false }
        return onExisting != .skip || !model.hasEntry(cleaned(row.name))
    }

    private func importRows(_ ready: [Row]) {
        let kinds = self.kinds
        let items = ready.compactMap { row -> (name: String, content: Data, merge: (Data) -> Data)? in
            guard let content = row.login.content(kinds) else { return nil }
            let login = row.login
            return (cleaned(row.name), content, { login.merged(into: $0, kinds: kinds) })
        }
        let conflict = onExisting
        working = true
        done = 0
        total = items.count
        message = nil
        Task { @MainActor in
            let result = await model.importEntries(items, onExisting: conflict) { done = $0 + 1 }
            let written = Set(ready.map(\.id))
            rows.removeAll { written.contains($0.id) }
            let text = summary(result)
            message = text
            working = false
            model.refresh()
            model.rebuildPasskeyIndex()
            finished = text
        }
    }

    private func summary(_ result: AppModel.ImportOutcome) -> String {
        var lines = [L("Imported \(result.added) entries.")]
        if result.replaced > 0 { lines.append(L("\(result.replaced) replaced.")) }
        if result.merged > 0 { lines.append(L("\(result.merged) merged.")) }
        if result.skipped > 0 { lines.append(L("\(result.skipped) left as they were.")) }
        if result.failed > 0 {
            lines.append(L("\(result.failed) could not be saved."))
            if let error = model.lastError { lines.append(error) }
        }
        return lines.joined(separator: " ")
    }
}
