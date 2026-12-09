import SwiftUI

/// A brand-new entry: password line, then an optional `username: ...`
/// line, then an optional `url: ...` line, each only when non-empty, then
/// (since 1.1) the optional `otpauth://` line last, the position
/// `pass otp append` gives it. With no password and a code, the URI is
/// the first line instead, which is exactly the entry `pass otp insert`
/// creates. Same assembly as Android's `NewEntryContent`.
///
/// 3.0: a login can have several websites, one `url:` line each, and an
/// entry can be a secret note with no password at all: an empty first
/// line, which is what every pass tool expects there, then its secrets as
/// hidden fields and its notes.
struct AddEntryView: View {
    private enum Kind: Hashable { case login, secret }

    private struct SecretRow: Identifiable {
        let id = UUID()
        var label = ""
        var value = ""
    }

    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var password = ""
    @State private var username = ""
    @State private var websites = [WebsiteRow(text: "")]
    @State private var kind: Kind = .login
    @State private var secrets = [SecretRow()]
    /// 3.0 (#7): a login's own extra fields, hidden like the password.
    @State private var extraFields: [SecretRow] = []
    /// 3.0: free text, saved as the plain lines under the fields.
    @State private var notes = ""
    /// The one-time code chosen in the setup sheet, held here until Save.
    @State private var otpauth: String?
    @State private var showingOtpSetup = false
    @State private var showingGenerator = false
    /// Why the last Save failed (no .gpg-id yet, no usable key, ...).
    @State private var saveError: String?
    /// 3.0: the name is taken; ask before replacing that entry.
    @State private var confirmReplace: Data?

    /// 3.0 (#10): `folder` starts the name inside the folder being
    /// browsed, so only the entry's own name is left to type.
    init(folder: String = "") {
        _name = State(initialValue: folder.isEmpty ? "" : folder + "/")
    }

    /// The name as it is saved: see `EntryName.clean`.
    private var entryName: String { EntryName.clean(name) }

    var body: some View {
        NavigationStack {
            Form {
                if let saveError {
                    Section {
                        Text(saveError)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }
                Section {
                    TextField("Name (e.g. web/github)", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Entry")
                } footer: {
                    // 3.0 (#10): the plus inside a folder starts the name
                    // with that folder; say what the slash means.
                    Text("Whatever comes before a slash is the folder the entry goes in.")
                }
                Section {
                    Picker("Kind", selection: $kind) {
                        Text("Login").tag(Kind.login)
                        Text("Secret note").tag(Kind.secret)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    if kind == .secret {
                        Text("For things that are not a login: a recovery phrase, backup codes, a PIN. There is no password; each secret is a hidden field.")
                    }
                }
                if kind == .secret {
                    Section {
                        ForEach(secrets) { row in
                            VStack(alignment: .leading) {
                                TextField("Label (e.g. recovery phrase)", text: secretLabel(row.id))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                RevealableField(title: L("Secret"), text: secretValue(row.id))
                            }
                        }
                        Button {
                            secrets.append(SecretRow())
                        } label: {
                            Label("Add another secret", systemImage: "plus")
                        }
                        .buttonStyle(.borderless)
                    } header: {
                        Text("Secrets")
                    }
                }
                if kind == .login {
                // 3.0 (#10): the same order as the Edit screen.
                Section("Username (optional)") {
                    TextField("username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section("Password") {
                    HStack {
                        RevealableField(title: L("Password"), text: $password)
                        Button("Generate") {
                            password = PasswordGenerator.generate()
                        }
                        .buttonStyle(.borderless)
                        Button {
                            showingGenerator = true
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Generator settings")
                        .accessibilityIdentifier("generatorSettingsButton")
                    }
                }
                Section {
                    WebsiteRowsEditor(rows: $websites)
                } header: {
                    Text("Websites (optional)")
                } footer: {
                    Text("Swipe a row left to remove it.")
                }
                Section("One-time code (optional)") {
                    if let otpauth {
                        if let summary = otpSummaryLine(uri: otpauth) {
                            Text(summary)
                        }
                        HStack {
                            Button("Change…") { showingOtpSetup = true }
                            Spacer()
                            Button("Remove", role: .destructive) { self.otpauth = nil }
                        }
                        .buttonStyle(.borderless)
                    } else {
                        Button("Add one-time code…") { showingOtpSetup = true }
                            .buttonStyle(.borderless)
                    }
                }
                Section {
                    ForEach($extraFields) { $row in
                        FieldRowEditor(label: $row.label, value: $row.value)
                    }
                    .onDelete { extraFields.remove(atOffsets: $0) }
                    Button {
                        extraFields.append(SecretRow())
                    } label: {
                        Label("Add another field", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                } header: {
                    Text("More fields (optional)")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("A new field is hidden like the password, unless it is named username, login, user, email or url.")
                        Text("Swipe a row left to remove it.")
                    }
                }
                }
                Section {
                    TextEditor(text: $notes)
                        .frame(minHeight: 90)
                } header: {
                    Text("Notes (optional)")
                } footer: {
                    if notes.split(separator: "\n").contains(where: { $0.contains(":") }) {
                        Text("A line with a colon in it is saved as a field, not as a note.")
                    }
                }
            }
            .navigationTitle("New entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("addCancelButton")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                }
            }
            .alert(
                "Replace the entry?",
                isPresented: Binding(
                    get: { confirmReplace != nil },
                    set: { if !$0 { confirmReplace = nil } }
                ),
                presenting: confirmReplace
            ) { content in
                Button("Replace", role: .destructive) {
                    if model.saveEntry(name: entryName, content: content, isNew: true) {
                        dismiss()
                    } else {
                        saveError = model.lastError
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("An entry named \(entryName) already exists. Replacing it saves this one in its place.")
            }
            .sheet(isPresented: $showingOtpSetup) {
                TOTPSetupSheet { uri in
                    otpauth = uri
                }
            }
            .sheet(isPresented: $showingGenerator) {
                GeneratorSheet { generated in
                    password = generated
                }
            }
        }
    }

    private var hasNotes: Bool {
        !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Label and value as they go on one line: no line breaks, and no
    /// colon in the label, which is where a field's name ends.
    private var secretLines: [(label: String, value: String)] { lines(secrets, unnamed: "secret") }

    /// A login's extra fields, the same way.
    private var extraLines: [(label: String, value: String)] { lines(extraFields, unnamed: "field") }

    private func lines(_ rows: [SecretRow], unnamed: String) -> [(label: String, value: String)] {
        rows.compactMap { row in
            let value = row.value.split(whereSeparator: \.isNewline).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { return nil }
            let label = row.label.replacingOccurrences(of: ":", with: " ")
                .split(whereSeparator: \.isNewline).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            return (label.isEmpty ? unnamed : label, value)
        }
    }

    private var canSave: Bool {
        guard !entryName.isEmpty, !EntryName.endsInFolder(name) else { return false }
        switch kind {
        case .login: return !password.isEmpty || otpauth != nil
        case .secret: return !secretLines.isEmpty || hasNotes
        }
    }

    private func secretLabel(_ id: UUID) -> Binding<String> {
        Binding(
            get: { secrets.first { $0.id == id }?.label ?? "" },
            set: { value in
                if let index = secrets.firstIndex(where: { $0.id == id }) { secrets[index].label = value }
            }
        )
    }

    private func secretValue(_ id: UUID) -> Binding<String> {
        Binding(
            get: { secrets.first { $0.id == id }?.value ?? "" },
            set: { value in
                if let index = secrets.firstIndex(where: { $0.id == id }) { secrets[index].value = value }
            }
        )
    }

    private func save() {
        var content: String
        if kind == .secret {
            // No password: the first line stays empty.
            content = "\n"
            for line in secretLines { content += "\(line.label): \(line.value)\n" }
        } else {
            let otpOnly = password.isEmpty && otpauth != nil
            content = (otpOnly ? otpauth ?? "" : password) + "\n"
            if !username.isEmpty { content += "username: \(username)\n" }
            for url in Websites.cleaned(websites) { content += "\(Websites.key): \(url)\n" }
            for line in extraLines { content += "\(line.label): \(line.value)\n" }
            if !otpOnly, let otpauth { content += otpauth + "\n" }
        }
        var data = Data(content.utf8)
        if !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            data = entrySetNotes(content: data, notes: notes)
        }
        switch model.addEntry(name: entryName, content: data) {
        case .saved: dismiss()
        case .exists: confirmReplace = data
        case .failed: saveError = model.lastError
        }
    }
}
