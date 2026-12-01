import SwiftUI

/// A share file handed to the app, waiting to be looked at.
struct IncomingShare: Identifiable {
    let id = UUID()
    var sealed: Data
}

/// 3.0: a shared entry arrived. Says what is in it, by kind and by field
/// name and never by value, and saves it under a name the receiver picks.
/// Nothing is written until Save. The receive key is deleted once the
/// entry is saved, so the same file cannot be opened twice.
struct ImportSharedEntryView: View {
    @EnvironmentObject var model: AppModel
    let incoming: IncomingShare
    var onClose: () -> Void

    @State private var shared: SharedEntry?
    @State private var name = ""
    @State private var failure: String?
    @State private var saveError: String?
    @State private var confirmReplace = false
    @State private var saved = false

    var body: some View {
        NavigationStack {
            Form {
                if let failure {
                    Section { Text(failure) }
                } else if saved {
                    Section {
                        Label("Saved as \(cleanName)", systemImage: "checkmark.circle.fill")
                    } footer: {
                        Text("The receive key is deleted. This file cannot be opened again.")
                    }
                } else if let shared {
                    Section {
                        TextField("Entry name", text: $name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } header: {
                        Text("Save as")
                    } footer: {
                        if model.hasEntry(cleanName) {
                            Text("An entry with this name already exists. Saving asks before replacing it.")
                        }
                    }
                    Section {
                        ForEach(summary(shared.content), id: \.self) { line in
                            Text(line)
                        }
                    } header: {
                        Text("What it holds")
                    } footer: {
                        Text("This file was encrypted to the key this phone showed. PassPony cannot tell who made it, so save it only if you were expecting it.")
                    }
                    if let saveError {
                        Section { Text(saveError).font(.footnote).foregroundStyle(.red) }
                    }
                }
            }
            .navigationTitle("Shared entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if saved || failure != nil {
                        Button("Done") { onClose() }
                    } else {
                        Button("Cancel") { onClose() }
                    }
                }
                if shared != nil, !saved, failure == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save(replacing: false) }
                            .disabled(cleanName.isEmpty)
                    }
                }
            }
            .alert("Replace the entry?", isPresented: $confirmReplace) {
                Button("Replace", role: .destructive) { save(replacing: true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("An entry named \(cleanName) already exists. Replacing it saves this one in its place.")
            }
        }
        .interactiveDismissDisabled()
        .onAppear { open() }
    }

    private var cleanName: String {
        name.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func open() {
        guard shared == nil, failure == nil else { return }
        do {
            let entry = try EntryShare.open(incoming.sealed)
            shared = entry
            name = entry.name
        } catch {
            failure = EntryShare.message(for: error)
        }
    }

    /// The entry by kind and by field name. No value is shown here.
    private func summary(_ content: Data) -> [String] {
        var lines: [String] = []
        if entryIsOtpOnly(content: content) {
            lines.append(L("A one-time code, and no password"))
        } else {
            lines.append(entryPassword(content: content).isEmpty ? L("No password") : L("A password"))
            if entryOtpKind(content: content) != nil { lines.append(L("A one-time code")) }
        }
        let fields = entryFields(content: content).map(\.key).filter { $0 != "passkey" }
        if !fields.isEmpty {
            lines.append(L("Fields: \(fields.joined(separator: ", "))"))
        }
        let passkeys = entryPasskeys(content: content)
        if !passkeys.isEmpty {
            lines.append(L("Passkeys for: \(passkeys.map(\.rpId).joined(separator: ", "))"))
        }
        if !entryNotes(content: content).isEmpty { lines.append(L("Notes")) }
        return lines
    }

    private func save(replacing: Bool) {
        guard let shared else { return }
        saveError = nil
        if replacing {
            guard model.saveEntry(name: cleanName, content: shared.content, isNew: false) else {
                saveError = model.lastError
                return
            }
        } else {
            switch model.addEntry(name: cleanName, content: shared.content) {
            case .saved:
                break
            case .exists:
                confirmReplace = true
                return
            case .failed:
                saveError = model.lastError
                return
            }
        }
        // One import per key: with the key gone the file is dead.
        ShareKeys.discard()
        self.shared = nil
        saved = true
    }
}
